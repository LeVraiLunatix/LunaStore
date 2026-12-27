//! Generic password items, under the same service and account names as earlier builds.
use isideload::util::storage::SideloadingStorage;
use rootcause::prelude::*;
use security_framework::passwords::{
    delete_generic_password, get_generic_password, set_generic_password,
};

const NOT_FOUND: i32 = -25300; // errSecItemNotFound

pub struct KeyringStorage {
    service_name: String,
}

impl KeyringStorage {
    pub fn new(service_name: String) -> Self {
        Self { service_name }
    }
}

impl SideloadingStorage for KeyringStorage {
    fn store(&self, key: &str, value: &str) -> Result<(), Report> {
        set_generic_password(&self.service_name, key, value.as_bytes())?;
        Ok(())
    }

    fn retrieve(&self, key: &str) -> Result<Option<String>, Report> {
        match get_generic_password(&self.service_name, key) {
            Ok(bytes) => Ok(Some(String::from_utf8(bytes)?)),
            Err(e) if e.code() == NOT_FOUND => Ok(None),
            Err(e) => Err(e.into()),
        }
    }

    fn delete(&self, key: &str) -> Result<bool, Report> {
        match delete_generic_password(&self.service_name, key) {
            Ok(()) => Ok(true),
            Err(e) if e.code() == NOT_FOUND => Ok(false),
            Err(e) => Err(e.into()),
        }
    }
}
