//! Prepares a user-chosen IPA for signing. The archive is untrusted input.
use plist::{Dictionary, Value as P};
use std::{
    collections::HashSet,
    fs,
    io::{self, Read},
    path::{Path, PathBuf},
};

const MAX_IPA: u64 = 1 << 30;
const MAX_EXPANDED: u64 = 3 << 30;
const SELF: &str = "app.lunastore.lunastore";

pub struct Prepared {
    pub app: PathBuf,
    pub targets: Vec<String>,
}

type Result<T> = std::result::Result<T, String>;

fn require(ok: bool, why: &str) -> Result<()> {
    if ok { Ok(()) } else { Err(why.into()) }
}

fn io_err(e: impl std::fmt::Display) -> String {
    format!("Lecture de l’IPA impossible : {e}")
}

/// A single path component that Windows stores exactly as written.
fn safe(part: &str) -> bool {
    let stem = part.split('.').next().unwrap_or("").to_ascii_uppercase();
    let numbered = stem.len() == 4
        && (stem.starts_with("COM") || stem.starts_with("LPT"))
        && stem.ends_with(|c: char| c.is_ascii_digit());
    !part.is_empty()
        && !part.ends_with([' ', '.'])
        && !part.contains(|c: char| c < ' ' || "<>:\"\\|?*".contains(c))
        && !matches!(stem.as_str(), "CON" | "PRN" | "AUX" | "NUL")
        && !numbered
}

fn extract(ipa: &Path, root: &Path) -> Result<PathBuf> {
    let size = fs::metadata(ipa).map_err(io_err)?.len();
    require(size > 0 && size <= MAX_IPA, "IPA vide ou de plus de 1 Gio.")?;
    let mut zip = zip::ZipArchive::new(fs::File::open(ipa).map_err(io_err)?).map_err(io_err)?;
    require(zip.len() <= 50_000, "IPA avec trop de fichiers.")?;
    let (mut seen, mut left) = (HashSet::new(), MAX_EXPANDED);
    for i in 0..zip.len() {
        let mut entry = zip.by_index(i).map_err(io_err)?;
        let name = entry.name().map_err(io_err)?.into_owned();
        let trimmed = name.strip_suffix('/').unwrap_or(&name);
        let link = entry.unix_mode().is_some_and(|m| m & 0o170000 == 0o120000);
        require(
            !link
                && name.len() <= 1024
                && trimmed.split('/').count() < 80
                && trimmed.split('/').all(safe)
                && seen.insert(trimmed.to_lowercase()),
            "IPA refusée : chemin ou lien dangereux.",
        )?;
        if !name.starts_with("Payload/") || entry.is_dir() {
            continue;
        }
        let dest = root.join(trimmed);
        fs::create_dir_all(dest.parent().ok_or("IPA refusée.")?).map_err(io_err)?;
        let mut file = fs::File::create_new(&dest).map_err(io_err)?;
        // The declared size can lie, so the limit applies to the bytes actually written.
        let copied = io::copy(&mut (&mut entry).take(left + 1), &mut file).map_err(io_err)?;
        require(copied <= left, "IPA trop grosse une fois décompressée.")?;
        left -= copied;
    }
    let apps: Vec<_> = fs::read_dir(root.join("Payload"))
        .map_err(|_| "Ce fichier n’est pas une IPA.".to_string())?
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| p.is_dir() && p.extension().is_some_and(|x| x == "app"))
        .collect();
    require(apps.len() == 1, "L’IPA doit contenir une seule application.")?;
    Ok(apps[0].clone())
}

/// ARM64 slice present and not FairPlay encrypted.
fn check_macho(data: &[u8]) -> Result<()> {
    let bad = || "Exécutable iOS illisible.".to_string();
    let le = |at: usize| data.get(at..at + 4).map(|b| u32::from_le_bytes(b.try_into().unwrap()));
    let be = |at: usize| data.get(at..at + 4).map(|b| u32::from_be_bytes(b.try_into().unwrap()));
    let mut base = 0;
    if be(0) == Some(0xCAFE_BABE) {
        let count = be(4).ok_or_else(bad)?.min(32) as usize;
        base = (0..count)
            .map(|i| 8 + i * 20)
            .find(|&at| be(at) == Some(0x0100_000C))
            .and_then(|at| be(at + 8))
            .ok_or_else(bad)? as usize;
    }
    require(
        le(base) == Some(0xFEED_FACF) && le(base + 4) == Some(0x0100_000C),
        "Cette application n’est pas compilée pour iPhone (ARM64).",
    )?;
    let commands = le(base + 16).ok_or_else(bad)?;
    let mut at = base + 32;
    for _ in 0..commands.min(4096) {
        let (cmd, size) = (le(at).ok_or_else(bad)?, le(at + 4).ok_or_else(bad)? as usize);
        require(size >= 8, "Exécutable iOS illisible.")?;
        if cmd == 0x21 || cmd == 0x2C {
            require(
                le(at + 16) == Some(0),
                "IPA chiffrée (App Store) : il faut une IPA déchiffrée.",
            )?;
        }
        at += size;
    }
    Ok(())
}

fn read_info(bundle: &Path) -> Result<(Dictionary, String)> {
    let path = bundle.join("Info.plist");
    let size = fs::metadata(&path).map_err(io_err)?.len();
    require(size <= 1 << 20, "Info.plist trop gros.")?;
    let info = P::from_file(&path)
        .map_err(io_err)?
        .into_dictionary()
        .ok_or("Info.plist illisible.")?;
    let id = info
        .get("CFBundleIdentifier")
        .and_then(P::as_string)
        .unwrap_or("")
        .to_owned();
    let valid = id.len() <= 220
        && id.contains('.')
        && id
            .split('.')
            .all(|p| !p.is_empty() && p.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-'));
    require(valid, "Identifiant d’application invalide.")?;
    let executable = info
        .get("CFBundleExecutable")
        .and_then(P::as_string)
        .unwrap_or("");
    require(
        safe(executable) && !executable.contains('/') && bundle.join(executable).is_file(),
        "Exécutable introuvable dans l’IPA.",
    )?;
    require(!bundle.join("SC_Info").exists(), "IPA chiffrée (App Store).")?;
    check_macho(&fs::read(bundle.join(executable)).map_err(io_err)?)?;
    Ok((info, id))
}

/// Extracts `ipa` into the empty folder `root` and moves its identifiers under the team's namespace.
pub fn prepare(ipa: &Path, team: &str, root: &Path) -> Result<Prepared> {
    let app = extract(ipa, root)?;
    let mut bundles = vec![app.clone()];
    if let Ok(entries) = fs::read_dir(app.join("PlugIns")) {
        for path in entries.filter_map(|e| e.ok().map(|e| e.path())) {
            if path.extension().is_some_and(|x| x == "appex") {
                bundles.push(path);
            }
        }
    }
    require(bundles.len() <= 12, "Trop d’extensions.")?;
    let prefix = format!("ls.{}.", team.to_lowercase());
    let mut targets = Vec::new();
    let mut original = String::new();
    for bundle in &bundles {
        let (mut info, id) = read_info(bundle)?;
        if targets.is_empty() {
            require(
                info.get("CFBundleVersion").and_then(P::as_string).is_some(),
                "Version de l’application absente.",
            )?;
            original = id.clone();
        } else {
            require(
                id.starts_with(&format!("{original}.")),
                "Extension étrangère à l’application.",
            )?;
        }
        let target = format!("{prefix}{id}");
        info.insert("CFBundleIdentifier".into(), P::String(target.clone()));
        if let Some(tasks) = info
            .get_mut("BGTaskSchedulerPermittedIdentifiers")
            .and_then(P::as_array_mut)
        {
            for task in tasks {
                let renamed = task
                    .as_string()
                    .filter(|v| v.starts_with(&format!("{id}.")))
                    .map(|v| format!("{prefix}{v}"));
                if let Some(value) = renamed {
                    *task = P::String(value);
                }
            }
        }
        P::Dictionary(info)
            .to_file_binary(bundle.join("Info.plist"))
            .map_err(io_err)?;
        targets.push(target);
    }
    // LunaStore renews itself from the archive it was installed from.
    if original.eq_ignore_ascii_case(SELF) {
        fs::copy(ipa, app.join("LunaSeed.ipa")).map_err(io_err)?;
    }
    Ok(Prepared { app, targets })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    fn macho(cryptid: u32) -> Vec<u8> {
        [0xFEED_FACF, 0x0100_000C, 0, 2, 1, 24, 0, 0, 0x2C, 24, 0, 0, cryptid, 0]
            .iter()
            .flat_map(|w: &u32| w.to_le_bytes())
            .collect()
    }

    fn run(name: &str, extra: &str, cryptid: u32) -> Result<Prepared> {
        let root = std::env::temp_dir().join(format!("luna-test-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        fs::create_dir_all(&root).unwrap();
        let mut info = Dictionary::new();
        for (k, v) in [
            ("CFBundleIdentifier", "com.example.app"),
            ("CFBundleExecutable", "App"),
            ("CFBundleVersion", "1"),
        ] {
            info.insert(k.into(), P::String(v.into()));
        }
        let mut plist = Vec::new();
        P::Dictionary(info).to_writer_xml(&mut plist).unwrap();
        let ipa = root.join("test.ipa");
        let mut zip = zip::ZipWriter::new(fs::File::create(&ipa).unwrap());
        for (path, data) in [
            ("Payload/A.app/Info.plist", plist),
            ("Payload/A.app/App", macho(cryptid)),
            (extra, b"x".to_vec()),
        ] {
            zip.start_file(path, zip::write::SimpleFileOptions::default()).unwrap();
            zip.write_all(&data).unwrap();
        }
        zip.finish().unwrap();
        let out = root.join("out");
        fs::create_dir(&out).unwrap();
        prepare(&ipa, "ABCDEFGHIJ", &out)
    }

    #[test]
    #[ignore = "Requires the Actions IPA in LUNA_TEST_IPA"]
    fn real_ipa_is_prepared_and_signed() {
        let ipa = PathBuf::from(std::env::var_os("LUNA_TEST_IPA").unwrap());
        let root = std::env::temp_dir().join(format!("luna-real-{}", std::process::id()));
        fs::create_dir_all(&root).unwrap();
        let done = prepare(&ipa, "ABCDEFGHIJ", &root).unwrap();
        assert_eq!(done.targets[0], "ls.abcdefghij.app.lunastore.lunastore");
        assert!(done.app.join("LunaSeed.ipa").is_file());
        let settings = apple_codesign_quick::BundleSigningSettings::new("ABCDEFGHIJ", Dictionary::new(), None);
        apple_codesign_quick::sign_bundle(&done.app, &settings).unwrap();
        fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn renames_and_rejects_dangerous_archives() {
        let ok = run("ok", "Payload/A.app/data", 0).unwrap();
        assert_eq!(ok.targets, ["ls.abcdefghij.com.example.app"]);
        assert_eq!(read_info(&ok.app).unwrap().1, ok.targets[0]);
        assert!(run("slip", "Payload/../../evil", 0).is_err());
        assert!(run("device", "Payload/A.app/NUL.txt", 0).is_err());
        assert!(run("crypted", "Payload/A.app/data", 1).is_err_and(|e| e.contains("chiffrée")));
    }
}
