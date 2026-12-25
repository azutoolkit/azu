//! Secrets in the system's store. No message here holds a value.
use crate::bridge::{Failure, Outcome};
use keyring::{Entry, Error};
use serde_json::{json, Value};

/// *app* keeps the entries of one app apart from those of others.
pub fn get(app: &str, name: &str) -> Outcome {
    match Entry::new(app, name).and_then(|entry| entry.get_password()) {
        Ok(value) => Ok(json!(value)),
        Err(Error::NoEntry) => Ok(Value::Null),
        Err(error) => Err(failure(error)),
    }
}

pub fn set(app: &str, name: &str, value: &str) -> Outcome {
    Entry::new(app, name).and_then(|entry| entry.set_password(value)).map(|_| Value::Null).map_err(failure)
}

pub fn delete(app: &str, name: &str) -> Outcome {
    match Entry::new(app, name).and_then(|entry| entry.delete_credential()) {
        Ok(()) | Err(Error::NoEntry) => Ok(Value::Null),
        Err(error) => Err(failure(error)),
    }
}

fn failure(error: Error) -> Failure {
    Failure::Failed(match error {
        Error::BadEncoding(_) => "The keychain entry is not text".into(),
        error if cfg!(target_os = "linux") => {
            format!("The system's keychain could not be used. Is a keyring service such as GNOME Keyring or KWallet running? ({error})")
        }
        error => format!("The system's keychain could not be used: {error}"),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_failure_never_shows_the_value() {
        let Failure::Failed(message) = failure(Error::BadEncoding(b"hunter2".to_vec())) else { panic!() };
        assert_eq!(message, "The keychain entry is not text");
    }
}
