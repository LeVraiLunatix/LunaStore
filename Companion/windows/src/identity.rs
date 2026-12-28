//! Only Apple development certificates for the selected team and keys in LunaStore's own store.
//! Do not depend on Apple's optional display metadata or forward raw Apple replies.
use super::*;
use der::Decode;
use isideload::{
    SideloadError, dev::certificates::DevelopmentCertificate, util::storage::SideloadingStorage,
};
use rcgen::{CertificateParams, DistinguishedName, DnType, KeyPair, PKCS_RSA_SHA256};
use rsa::{
    RsaPrivateKey,
    pkcs1::EncodeRsaPublicKey,
    pkcs8::{DecodePrivateKey, EncodePrivateKey, LineEnding},
};
use x509_cert::Certificate;

fn slot(email: &str) -> String {
    format!("{}/key", digest(email.trim().as_bytes()))
}

fn read_key(storage: &dyn SideloadingStorage, name: &str) -> Result<Option<RsaPrivateKey>> {
    let Some(bytes) = storage.retrieve_data(name).map_err(|_| "cert_read")? else {
        return Ok(None);
    };
    let bytes = Zeroizing::new(bytes);
    let key = RsaPrivateKey::from_pkcs8_der(&bytes).map_err(|_| "cert_key")?;
    key.validate().map_err(|_| "cert_key")?;
    Ok(Some(key))
}

fn local_keys(storage: &dyn SideloadingStorage, email: &str) -> Result<Vec<RsaPrivateKey>> {
    let original = slot(email);
    let canonical = slot(&email.to_lowercase());
    let mut keys = vec![];
    if let Some(key) = read_key(storage, &original)? {
        keys.push(key);
    }
    if original != canonical {
        if let Some(key) = read_key(storage, &canonical)? {
            keys.push(key);
        }
    }
    Ok(keys)
}

fn create_key(storage: &dyn SideloadingStorage, email: &str) -> Result<RsaPrivateKey> {
    let name = slot(&email.to_lowercase());
    if let Some(existing) = read_key(storage, &name)? {
        return Ok(existing);
    }
    let key = RsaPrivateKey::new(&mut rand::rngs::OsRng, 2048).map_err(|_| "cert_generate")?;
    let encoded = key.to_pkcs8_der().map_err(|_| "cert_generate")?;
    storage
        .store_data(&name, encoded.as_bytes())
        .map_err(|_| "cert_save")?;
    let saved = read_key(storage, &name)?.ok_or("cert_save")?;
    if saved.to_public_key() != key.to_public_key() {
        return Err("cert_save");
    }
    Ok(saved)
}

fn matches(cert: &Certificate, key: &RsaPrivateKey) -> bool {
    let Ok(public) = key.to_public_key().to_pkcs1_der() else {
        return false;
    };
    cert.tbs_certificate
        .subject_public_key_info
        .subject_public_key
        .as_bytes()
        == Some(public.as_bytes())
}

fn active(row: &DevelopmentCertificate, cert: &Certificate, now: SystemTime) -> bool {
    let dates = cert.tbs_certificate.validity;
    let status = row.status.as_deref().unwrap_or("").to_ascii_lowercase();
    !matches!(
        status.as_str(),
        "revoked" | "invalid" | "expired" | "inactive" | "disabled"
    ) && dates.not_before.to_system_time() <= now
        && now < dates.not_after.to_system_time()
}

fn parse(row: &DevelopmentCertificate) -> Option<Certificate> {
    Certificate::from_der(row.cert_content.as_ref()?.as_ref()).ok()
}

fn select(
    certs: &[DevelopmentCertificate],
    keys: &[RsaPrivateKey],
    now: SystemTime,
) -> Option<CertificateIdentity> {
    certs
        .iter()
        .filter_map(|row| {
            let certificate = parse(row)?;
            if !active(row, &certificate, now) {
                return None;
            }
            let key = keys.iter().find(|k| matches(&certificate, k))?;
            Some(CertificateIdentity {
                machine_id: row.machine_id.clone().unwrap_or_default(),
                machine_name: row.machine_name.clone().unwrap_or_default(),
                private_key: key.clone(),
                certificate,
            })
        })
        .max_by_key(|identity| {
            identity
                .certificate
                .tbs_certificate
                .validity
                .not_after
                .to_system_time()
        })
}

/// A free account gets a single certificate, so the iPhone signs with the key the PC left in
/// its sandbox over USB. It is kept only if it matches a certificate and ours match none.
#[cfg(any(feature = "mobile", test))]
fn adopt(
    storage: &dyn SideloadingStorage,
    file: &std::path::Path,
    email: &str,
    certs: &[DevelopmentCertificate],
    keys: &mut Vec<RsaPrivateKey>,
) -> Result<()> {
    let Ok(bytes) = std::fs::read(file) else {
        return Ok(());
    };
    let bytes = Zeroizing::new(bytes);
    let _ = std::fs::remove_file(file);
    let now = SystemTime::now();
    if select(certs, keys, now).is_some() {
        return Ok(());
    }
    let Ok(key) = RsaPrivateKey::from_pkcs8_der(&bytes) else {
        return Ok(());
    };
    if select(certs, std::slice::from_ref(&key), now).is_some() {
        storage
            .store_data(&slot(&email.to_lowercase()), &bytes)
            .map_err(|_| "cert_save")?;
        keys.push(key);
    }
    Ok(())
}

/// Puts the signing key where `adopt` reads it, inside LunaStore's own sandbox.
#[cfg(not(feature = "mobile"))]
pub(super) async fn share(
    provider: &UsbmuxdProvider,
    bundle: &str,
    key: &RsaPrivateKey,
) -> Result<()> {
    use idevice::{afc::opcode::AfcFopenMode, house_arrest::HouseArrestClient};
    let encoded = key.to_pkcs8_der().map_err(|_| "share")?;
    let house = HouseArrestClient::connect(provider)
        .await
        .map_err(|_| "share")?;
    let mut container = house.vend_container(bundle).await.map_err(|_| "share")?;
    let mut file = container
        .open("tmp/LunaCert.key", AfcFopenMode::WrOnly)
        .await
        .map_err(|_| "share")?;
    file.write_entire(encoded.as_bytes())
        .await
        .map_err(|_| "share")?;
    file.close().await.map_err(|_| "share")
}

fn portal_error(report: &rootcause::Report, stage: &'static str) -> &'static str {
    let code =
        report
            .iter_reports()
            .find_map(|r| match r.downcast_current_context::<SideloadError>() {
                Some(SideloadError::DeveloperError(code, _)) => Some(*code),
                _ => None,
            });
    match code {
        Some(7460) if stage == "cert_request" => "cert_quota",
        Some(n) => {
            #[cfg(not(feature = "mobile"))]
            send(json!({"apple_code":n}));
            #[cfg(feature = "mobile")]
            let _ = n;
            stage
        }
        None => stage,
    }
}

async fn list(
    session: &mut DeveloperSession,
    team: &DeveloperTeam,
) -> Result<Vec<DevelopmentCertificate>> {
    session
        .list_ios_certs(team)
        .await
        .map_err(|e| portal_error(&e, "cert_list"))
}

pub(super) async fn inspect(
    session: &mut DeveloperSession,
    team: &DeveloperTeam,
    email: &str,
) -> Result<Value> {
    let certs = list(session, team).await?;
    let storage = KeyringStorage::new("LunaStore.Development".into());
    let keys = local_keys(&storage, email)?;
    let now = SystemTime::now();
    let mut rows = Vec::new();
    for row in &certs {
        let Some(cert) = parse(row) else {
            rows.push(json!({"unreadable":true,"serial":row.serial_number}));
            continue;
        };
        let until = cert
            .tbs_certificate
            .validity
            .not_after
            .to_system_time()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs();
        let label: String = row
            .machine_name
            .as_deref()
            .unwrap_or("")
            .chars()
            .filter(|c| c.is_alphanumeric() || " ._()-".contains(*c))
            .take(48)
            .collect();
        rows.push(
            json!({"machine":label,"serial":row.serial_number,"expiry":until,"active":active(row,&cert,now),
            "matching":keys.iter().any(|key|matches(&cert,key))}),
        );
    }
    Ok(json!({"local":!keys.is_empty(),"entries":rows}))
}

fn request_pem(key: &RsaPrivateKey) -> Result<String> {
    let mut params = CertificateParams::new(Vec::<String>::new()).map_err(|_| "cert_csr")?;
    let mut name = DistinguishedName::new();
    name.push(DnType::CountryName, "US");
    name.push(DnType::OrganizationName, "LunaStore");
    name.push(DnType::CommonName, "LunaStore Development");
    params.distinguished_name = name;
    let encoded = key.to_pkcs8_pem(LineEnding::LF).map_err(|_| "cert_csr")?;
    let pair = KeyPair::from_pkcs8_pem_and_sign_algo(&encoded, &PKCS_RSA_SHA256)
        .map_err(|_| "cert_csr")?;
    params
        .serialize_request(&pair)
        .and_then(|csr| csr.pem())
        .map_err(|_| "cert_csr")
}

pub(super) async fn resolve(
    session: &mut DeveloperSession,
    team: &DeveloperTeam,
    email: &str,
) -> Result<CertificateIdentity> {
    let storage = KeyringStorage::new("LunaStore.Development".into());
    let mut keys = local_keys(&storage, email)?;
    let certs = list(session, team).await?;
    #[cfg(feature = "mobile")]
    adopt(
        &storage,
        &std::env::temp_dir().join("LunaCert.key"),
        email,
        &certs,
        &mut keys,
    )?;
    if let Some(identity) = select(&certs, &keys, SystemTime::now()) {
        return Ok(identity);
    }
    if certs
        .iter()
        .any(|row| row.cert_content.is_some() && parse(row).is_none())
    {
        return Err("cert_format");
    }
    if keys.is_empty() {
        keys.push(create_key(&storage, email)?);
    }
    let csr = request_pem(&keys[0])?;
    // A single CSR, even on a timeout. Apple's listing may lag behind issuance.
    let response = session
        .submit_development_csr(team, csr, "LunaStore".to_owned(), None)
        .await;
    if let Err(ref err) = response {
        let code = portal_error(err, "cert_request");
        if code == "cert_quota" {
            return Err(code);
        }
    }
    for delay in [0, 1, 3] {
        if delay > 0 {
            tokio::time::sleep(Duration::from_secs(delay)).await;
        }
        let current = list(session, team).await?;
        if let Some(identity) = select(&current, &keys, SystemTime::now()) {
            return Ok(identity);
        }
    }
    if response.is_err() {
        Err("cert_request")
    } else {
        Err("cert_pending")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use isideload::util::storage::InMemoryStorage;

    #[test]
    fn only_a_confirmed_limit_is_a_quota_error() {
        let err: rootcause::Report = SideloadError::DeveloperError(7460, "ignored".into()).into();
        assert_eq!(portal_error(&err, "cert_request"), "cert_quota");
        let err: rootcause::Report = SideloadError::PlistParseError("ignored".into()).into();
        assert_eq!(portal_error(&err, "cert_request"), "cert_request");
    }

    #[test]
    fn matching_does_not_depend_on_machine_metadata() {
        let storage = InMemoryStorage::new();
        let key = create_key(&storage, "Local@EXAMPLE.TEST").unwrap();
        let stored = local_keys(&storage, "Local@EXAMPLE.TEST").unwrap();
        assert_eq!(stored.len(), 1);
        assert!(
            request_pem(&key)
                .unwrap()
                .contains("BEGIN CERTIFICATE REQUEST")
        );
        let pem = key.to_pkcs8_pem(LineEnding::LF).unwrap();
        let pair = KeyPair::from_pkcs8_pem_and_sign_algo(&pem, &PKCS_RSA_SHA256).unwrap();
        let cert = CertificateParams::new(Vec::<String>::new())
            .unwrap()
            .self_signed(&pair)
            .unwrap();
        let mut row: DevelopmentCertificate = serde_json::from_str("{}").unwrap();
        row.cert_content = Some(plist::Data::new(cert.der().to_vec()));
        let now = SystemTime::now();
        assert!(select(&[row.clone()], &stored, now).is_some());
        assert!(select(&[row.clone()], &[], now).is_none());
        // The PC's key is taken over only when it matches, and the file never stays.
        let file = std::env::temp_dir().join(format!("luna-cert-{}", std::process::id()));
        let phone = InMemoryStorage::new();
        let mut keys = vec![];
        std::fs::write(&file, key.to_pkcs8_der().unwrap().as_bytes()).unwrap();
        adopt(&phone, &file, "a@b.test", &[], &mut keys).unwrap();
        assert!(keys.is_empty() && !file.exists());
        std::fs::write(&file, key.to_pkcs8_der().unwrap().as_bytes()).unwrap();
        adopt(&phone, &file, "a@b.test", std::slice::from_ref(&row), &mut keys).unwrap();
        assert!(keys.len() == 1 && !file.exists());
        assert_eq!(local_keys(&phone, "a@b.test").unwrap().len(), 1);
        row.machine_name = Some("Renamed".into());
        assert!(select(&[row.clone()], &stored, now).is_some());
        let expiry = parse(&row)
            .unwrap()
            .tbs_certificate
            .validity
            .not_after
            .to_system_time();
        assert!(select(&[row.clone()], &stored, expiry).is_none());
        row.status = Some("Revoked".into());
        assert!(select(&[row], &stored, now).is_none());
    }
}
