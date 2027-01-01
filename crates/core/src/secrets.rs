//! Credentials in the OS keystore (SPEC 6): Windows Credential Manager, the Secret Service on
//! Linux (also under Flatpak, which may talk to `org.freedesktop.secrets`), Keychain on macOS.
//! The database never sees them, and they are never logged. `COYOTL_TMDB_KEY` overrides the
//! keystore for development and automated tests; it is never written anywhere.
//! `COYOTL_DISABLE_KEYSTORE` turns the keystore off (tests).

const SERVICE: &str = "coyotl";
const TMDB_USER: &str = "tmdb-api-key";

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum KeychainAccess {
    Silent,
    UserRequested,
}

fn keychain<T>(
    access: KeychainAccess,
    operation: impl FnOnce() -> Result<T, keyring::Error>,
) -> Result<T, keyring::Error> {
    #[cfg(target_os = "macos")]
    {
        use security_framework::os::macos::keychain::SecKeychain;
        // The native store uses the login keychain. Its interaction setting is process-wide,
        // so an explicit authorization and any background reads or writes must run serially.
        static INTERACTION: std::sync::Mutex<()> = std::sync::Mutex::new(());
        let _serial = INTERACTION.lock().unwrap();
        let platform_error = |error| keyring::Error::PlatformFailure(Box::new(error));
        let _silent = if access == KeychainAccess::Silent
            && SecKeychain::user_interaction_allowed().map_err(platform_error)?
        {
            Some(SecKeychain::disable_user_interaction().map_err(platform_error)?)
        } else {
            None
        };
        operation()
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = access;
        operation()
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum KeySource {
    Environment,
    Keystore,
    /// Issue #52: entered, but the keystore could not keep it; it works until the app closes.
    Session,
}

/// What the start-up found for the TMDB key (issue #52).
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum KeyLoad {
    Found(String, KeySource),
    /// The keystore works and has no key.
    Absent,
    /// No keystore can be reached (none installed, locked, or it keeps nothing): the reason.
    Unavailable(String),
}

/// The key state shown in Settings (issue #52): `keystore`, `environment`, `session` (could not
/// be stored), `none`, or `unavailable` (no key, and no keystore to keep one).
pub fn key_state(source: Option<KeySource>, keystore: &Result<(), String>) -> &'static str {
    match source {
        Some(KeySource::Keystore) => "keystore",
        Some(KeySource::Environment) => "environment",
        Some(KeySource::Session) => "session",
        None if keystore.is_err() => "unavailable",
        None => "none",
    }
}

/// Blocking. Whether a keystore that keeps secrets across restarts is available. A store that
/// keeps them in memory only (keyring's mock store) counts as unavailable, so a secret is never
/// silently lost at exit.
pub fn keystore_status() -> Result<(), String> {
    keychain(
        KeychainAccess::Silent,
        || Ok(keyring::Entry::store_status()),
    )
    .map_err(|error| error.to_string())?
    .as_ref()
    .map_err(|error| error.to_string())?;
    match keyring_core::get_default_store().map(|s| s.persistence()) {
        Some(keyring_core::CredentialPersistence::EntryOnly)
        | Some(keyring_core::CredentialPersistence::ProcessOnly) => {
            Err("the credential store keeps nothing after the app closes".into())
        }
        Some(_) => Ok(()),
        None => Err("no credential store".into()),
    }
}

/// Blocking: call from `spawn_blocking`.
pub fn load_tmdb_key() -> KeyLoad {
    load_tmdb_key_with_access(KeychainAccess::Silent)
}

pub(crate) fn load_tmdb_key_with_access(access: KeychainAccess) -> KeyLoad {
    // Tests and sandboxed runs must never pick up the user's real key.
    if std::env::var_os("COYOTL_DISABLE_KEYSTORE").is_some() {
        return KeyLoad::Absent;
    }
    if let Ok(k) = std::env::var("COYOTL_TMDB_KEY")
        && !k.trim().is_empty()
    {
        return KeyLoad::Found(k.trim().to_string(), KeySource::Environment);
    }
    if let Err(e) = keystore_status() {
        return KeyLoad::Unavailable(e);
    }
    match keychain(access, || {
        keyring::Entry::new(SERVICE, TMDB_USER)?.get_password()
    }) {
        Ok(k) if !k.trim().is_empty() => KeyLoad::Found(k, KeySource::Keystore),
        Ok(_) | Err(keyring::Error::NoEntry) => KeyLoad::Absent,
        Err(e @ (keyring::Error::NoStorageAccess(_) | keyring::Error::PlatformFailure(_))) => {
            tracing::warn!("the system keystore cannot be read: {e}");
            KeyLoad::Unavailable(e.to_string())
        }
        Err(e) => {
            tracing::warn!("the stored TMDB key cannot be read: {e}");
            KeyLoad::Absent
        }
    }
}

/// Blocking. Returns a user-facing reason when the keystore is unavailable.
/// Never falls back to another place: without a keystore the key is not kept at all.
pub fn store_tmdb_key(key: &str) -> Result<(), String> {
    let unavailable = |e: String| {
        format!(
            "The key could not be stored: the system keystore is not available ({e}). It works until the app closes. Install or unlock a keyring (for example GNOME Keyring or KWallet), then enter the key again."
        )
    };
    keystore_status().map_err(unavailable)?;
    keychain(KeychainAccess::UserRequested, || {
        keyring::Entry::new(SERVICE, TMDB_USER)?.set_password(key)
    })
    .map_err(|e| unavailable(e.to_string()))
}

/// Blocking. Removes the keystore entry; an entry that is already gone is fine.
pub fn clear_tmdb_key() -> Result<(), String> {
    if std::env::var_os("COYOTL_DISABLE_KEYSTORE").is_some() {
        return Ok(());
    }
    match keychain(KeychainAccess::UserRequested, || {
        keyring::Entry::new(SERVICE, TMDB_USER)?.delete_credential()
    }) {
        Ok(()) | Err(keyring::Error::NoEntry) => Ok(()),
        Err(e) => Err(format!(
            "The key could not be removed from the system keystore ({e})."
        )),
    }
}

// ---- network source passwords --------------------------------------------------------------

/// Passwords kept for this session when the keystore is off or unavailable.
fn memory() -> &'static std::sync::Mutex<std::collections::HashMap<String, String>> {
    static M: std::sync::OnceLock<std::sync::Mutex<std::collections::HashMap<String, String>>> =
        std::sync::OnceLock::new();
    M.get_or_init(Default::default)
}

fn keystore_disabled() -> bool {
    std::env::var_os("COYOTL_DISABLE_KEYSTORE").is_some()
}

/// Blocking. `reference` is the source's `credential_ref`. Returns a user-facing warning when
/// the password can only be kept until the app closes.
pub fn store_password(reference: &str, password: &str) -> Result<(), String> {
    store_password_with_access(reference, password, KeychainAccess::Silent)
}

pub(crate) fn store_password_with_access(
    reference: &str,
    password: &str,
    access: KeychainAccess,
) -> Result<(), String> {
    memory()
        .lock()
        .unwrap()
        .insert(reference.to_string(), password.to_string());
    if keystore_disabled() {
        return Ok(());
    }
    if password.is_empty() {
        if access == KeychainAccess::Silent {
            delete_password(reference);
            return Ok(());
        }
        return match keychain(access, || {
            keyring::Entry::new(SERVICE, reference)?.delete_credential()
        }) {
            Ok(()) | Err(keyring::Error::NoEntry) => Ok(()),
            Err(error) => Err(format!(
                "The saved password could not be removed from the credential store ({error})."
            )),
        };
    }
    keychain(access, || {
        keyring::Entry::new(SERVICE, reference)?.set_password(password)
    })
    .map_err(|e| {
        format!(
            "The system keystore is not available ({e}). The password works until the app closes."
        )
    })
}

/// Blocking. An empty string when nothing is stored (guest access, NFS).
pub fn load_password(reference: &str) -> String {
    load_password_with_access(reference, KeychainAccess::Silent).unwrap_or_default()
}

pub(crate) fn load_password_with_access(
    reference: &str,
    access: KeychainAccess,
) -> Result<String, keyring::Error> {
    if let Some(p) = memory().lock().unwrap().get(reference) {
        return Ok(p.clone());
    }
    if keystore_disabled() {
        return Ok(String::new());
    }
    let p = match keychain(access, || {
        keyring::Entry::new(SERVICE, reference)?.get_password()
    }) {
        Ok(p) => p,
        Err(keyring::Error::NoEntry) => return Ok(String::new()),
        Err(error) => return Err(error),
    };
    memory()
        .lock()
        .unwrap()
        .insert(reference.to_string(), p.clone());
    Ok(p)
}

/// Issue #198: the keystore entry of the passphrase of a share's client certificate.
pub fn cert_ref(reference: &str) -> String {
    format!("{reference}:cert")
}

/// Blocking: a source's or share's password and client certificate passphrase go.
pub fn delete_secrets(reference: &str) {
    delete_password(reference);
    delete_password(&cert_ref(reference));
}

/// Remove a user-selected credential, allowing the system to ask for approval.
pub(crate) fn remove_selected_password(reference: &str) -> Result<(), keyring::Error> {
    if !keystore_disabled() {
        match keychain(KeychainAccess::UserRequested, || {
            keyring::Entry::new(SERVICE, reference)?.delete_credential()
        }) {
            Ok(()) | Err(keyring::Error::NoEntry) => {}
            Err(error) => return Err(error),
        }
    }
    memory().lock().unwrap().remove(reference);
    Ok(())
}

/// Blocking.
pub fn delete_password(reference: &str) {
    memory().lock().unwrap().remove(reference);
    if keystore_disabled() {
        return;
    }
    let _ = keychain(KeychainAccess::Silent, || {
        keyring::Entry::new(SERVICE, reference)?.delete_credential()
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_key_state() {
        let ok = Ok(());
        let gone = Err("no keystore".to_string());
        assert_eq!(key_state(Some(KeySource::Keystore), &ok), "keystore");
        assert_eq!(key_state(Some(KeySource::Environment), &ok), "environment");
        assert_eq!(
            key_state(Some(KeySource::Environment), &gone),
            "environment"
        );
        assert_eq!(key_state(Some(KeySource::Session), &gone), "session");
        assert_eq!(key_state(None, &ok), "none");
        assert_eq!(key_state(None, &gone), "unavailable");
    }

    /// Release builds must keep secrets in a real keystore: keyring's in-memory mock store would
    /// lose them at exit. Where a store is available, it must persist.
    #[test]
    fn the_keystore_is_never_the_mock_store() {
        // Only inside the throwaway keyring of tools/test-keystore.sh, never the user's.
        if std::env::var_os("COYOTL_TEST_KEYRING").is_none() {
            return;
        }
        {
            assert!(
                keyring::Entry::store_status().is_ok(),
                "no keystore in the test session"
            );
            let store = keyring_core::get_default_store().expect("a default store");
            assert!(!store.vendor().contains("Mock"), "{}", store.vendor());
            assert!(!matches!(
                store.persistence(),
                keyring_core::CredentialPersistence::EntryOnly
                    | keyring_core::CredentialPersistence::ProcessOnly
            ));
        }
    }
}
