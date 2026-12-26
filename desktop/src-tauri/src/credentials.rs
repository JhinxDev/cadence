//! The Navidrome password, kept in Windows Credential Manager.

use keyring::{Entry, Error};

const SERVICE: &str = "dev.jhinx.cadence.desktop";

fn entry(account: &str) -> Result<Entry, String> {
    if account.is_empty() || account.len() > 200 {
        return Err("Invalid account name".to_string());
    }
    Entry::new(SERVICE, account).map_err(|e| format!("Credential store unavailable: {e}"))
}

#[tauri::command]
pub async fn credential_set(account: String, password: String) -> Result<(), String> {
    entry(&account)?
        .set_password(&password)
        .map_err(|e| format!("Could not save the password: {e}"))
}

#[tauri::command]
pub async fn credential_get(account: String) -> Result<Option<String>, String> {
    match entry(&account)?.get_password() {
        Ok(password) => Ok(Some(password)),
        Err(Error::NoEntry) => Ok(None),
        Err(e) => Err(format!("Could not read the password: {e}")),
    }
}

#[tauri::command]
pub async fn credential_delete(account: String) -> Result<(), String> {
    match entry(&account)?.delete_credential() {
        Ok(()) | Err(Error::NoEntry) => Ok(()),
        Err(e) => Err(format!("Could not remove the password: {e}")),
    }
}
