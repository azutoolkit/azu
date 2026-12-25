use crate::Problem;
use std::{
    fs,
    io::{Read, Seek, Write},
    os::{
        fd::AsRawFd,
        unix::{
            ffi::OsStrExt,
            fs::OpenOptionsExt,
            net::{UnixListener, UnixStream},
        },
    },
    path::Path,
};
use tauri::Manager;

/// Held while the app is open. The system lets go of it when the shell ends, however it ends.
pub struct Instance {
    lock: fs::File,
}

impl Drop for Instance {
    fn drop(&mut self) {
        // closing the file is not enough while a program that is being started still has a copy of it
        // SAFETY: the file is open
        unsafe { libc::flock(self.lock.as_raw_fd(), libc::LOCK_UN) };
    }
}

/// Makes this the one open app of its data folder. If another is open, that one's window comes to the front instead.
pub fn claim(data: &Path, run: &Path, app: &tauri::AppHandle) -> Result<Option<Instance>, Problem> {
    let app = app.clone();
    claim_with(data, run, move || {
        if let Some(window) = app.get_webview_window("main") {
            let _ = crate::features::show(&window);
        }
    })
}

fn claim_with(data: &Path, run: &Path, on_second: impl Fn() + Send + 'static) -> Result<Option<Instance>, Problem> {
    let mut lock = fs::OpenOptions::new().read(true).write(true).create(true).truncate(false).mode(0o600).open(data.join("shell.lock"))?;
    // SAFETY: the file is open; the lock belongs to it
    if unsafe { libc::flock(lock.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } != 0 {
        let error = std::io::Error::last_os_error();
        if error.raw_os_error() != Some(libc::EWOULDBLOCK) {
            return Err(error.into());
        }
        let mut path = Vec::new();
        lock.read_to_end(&mut path)?;
        let _ = UnixStream::connect(Path::new(std::ffi::OsStr::from_bytes(&path)));
        return Ok(None);
    }
    let path = run.join("show.sock");
    let listener = UnixListener::bind(&path)?;
    lock.set_len(0)?;
    lock.rewind()?;
    lock.write_all(path.as_os_str().as_bytes())?;
    std::thread::spawn(move || listener.incoming().flatten().for_each(|_| on_second()));
    Ok(Some(Instance { lock }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{sync::mpsc, time::Duration};

    #[test]
    fn the_second_start_shows_the_first() {
        let home = tempfile::tempdir().unwrap();
        let (one, two) = (home.path().join("1"), home.path().join("2"));
        fs::create_dir(&one).unwrap();
        fs::create_dir(&two).unwrap();
        let (tell, told) = mpsc::channel();
        let first = claim_with(home.path(), &one, move || tell.send(()).unwrap()).unwrap();
        assert!(first.is_some());
        assert!(claim_with(home.path(), &two, || {}).unwrap().is_none());
        told.recv_timeout(Duration::from_secs(5)).unwrap();
        // a program that is being started has a copy of every open file for a moment
        let _copy = first.as_ref().unwrap().lock.try_clone().unwrap();
        drop(first);
        assert!(claim_with(home.path(), &two, || {}).unwrap().is_some());
    }
}
