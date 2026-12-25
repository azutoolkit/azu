use std::{
    fs, io,
    io::Write,
    os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt},
    path::{Path, PathBuf},
};

/// Makes *path* a folder only this user can open.
pub fn private_dir(path: &Path) -> io::Result<()> {
    fs::DirBuilder::new().recursive(true).mode(0o700).create(path)?;
    fs::set_permissions(path, fs::Permissions::from_mode(0o700))
}

/// Replaces *path* in one step with a file only this user can read.
pub fn write_private(path: &Path, bytes: &[u8]) -> io::Result<()> {
    let draft = path.with_extension(format!("{}.tmp", std::process::id()));
    let _ = fs::remove_file(&draft);
    let mut file = fs::OpenOptions::new().write(true).create_new(true).mode(0o600).open(&draft)?;
    file.write_all(bytes)?;
    file.sync_all()?;
    fs::rename(draft, path)
}

/// The folder with this run's sockets, removed at the end. Its path is short: macOS takes 104 bytes for a socket's.
pub struct RunDir(PathBuf);

impl RunDir {
    pub fn new() -> io::Result<Self> {
        let base = std::env::var_os("XDG_RUNTIME_DIR").map(PathBuf::from).filter(|dir| dir.is_dir()).unwrap_or_else(std::env::temp_dir);
        remove_abandoned(&base);
        for attempt in 0..100 {
            let path = base.join(format!("azu-{}-{attempt}", std::process::id()));
            // one that exists is someone else's, or a crashed run's: never used again
            match fs::DirBuilder::new().mode(0o700).create(&path) {
                Ok(()) => return Ok(Self(path)),
                Err(error) if error.kind() == io::ErrorKind::AlreadyExists => continue,
                Err(error) => return Err(error),
            }
        }
        Err(io::Error::other("no free name for the folder of the sockets"))
    }

    pub fn path(&self) -> &Path {
        &self.0
    }
}

/// Removes the folders of runs that crashed: ours by name, and no program has their number any more.
fn remove_abandoned(base: &Path) {
    for entry in fs::read_dir(base).into_iter().flatten().flatten() {
        let name = entry.file_name();
        let number = name.to_str().and_then(|name| name.strip_prefix("azu-")?.split_once('-')?.0.parse::<libc::pid_t>().ok());
        let Some(number) = number.filter(|number| *number > 0) else { continue };
        // SAFETY: signal 0 only asks whether the program exists
        let is_gone = unsafe { libc::kill(number, 0) } != 0 && io::Error::last_os_error().raw_os_error() == Some(libc::ESRCH);
        if is_gone && entry.file_type().is_ok_and(|kind| kind.is_dir()) {
            for socket in ["app.sock", "bridge.sock", "show.sock"] {
                let _ = fs::remove_file(entry.path().join(socket));
            }
            let _ = fs::remove_dir(entry.path());
        }
    }
}

impl Drop for RunDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn mode(path: &Path) -> u32 {
        fs::metadata(path).unwrap().permissions().mode() & 0o777
    }

    #[test]
    fn files_and_folders_are_private() {
        let home = tempfile::tempdir().unwrap();
        let folder = home.path().join("a/b");
        private_dir(&folder).unwrap();
        assert_eq!(mode(&folder), 0o700);
        let file = folder.join("cookies.json");
        write_private(&file, b"one").unwrap();
        write_private(&file, b"two").unwrap();
        assert_eq!((mode(&file), fs::read(&file).unwrap()), (0o600, b"two".to_vec()));
        assert_eq!(fs::read_dir(&folder).unwrap().count(), 1);
    }

    #[test]
    fn only_folders_of_crashed_runs_are_removed() {
        let base = tempfile::tempdir().unwrap();
        let mut ended = std::process::Command::new("true").spawn().unwrap();
        ended.wait().unwrap();
        let abandoned = format!("azu-{}-0", ended.id());
        let kept = [format!("azu-{}-0", std::process::id()), "azu-notes".into(), format!("azu-{}-1", ended.id())];
        fs::create_dir(base.path().join(&abandoned)).unwrap();
        fs::write(base.path().join(&abandoned).join("app.sock"), "").unwrap();
        kept.iter().for_each(|name| fs::create_dir(base.path().join(name)).unwrap());
        fs::write(base.path().join(&kept[2]).join("notes.txt"), "a file that is not the shell's").unwrap();
        remove_abandoned(base.path());
        assert!(!base.path().join(&abandoned).exists());
        assert!(kept.iter().all(|name| base.path().join(name).exists()));
    }

    #[test]
    fn a_run_has_its_own_folder_and_leaves_none() {
        let (one, two) = (RunDir::new().unwrap(), RunDir::new().unwrap());
        assert_ne!(one.path(), two.path());
        assert_eq!(mode(one.path()), 0o700);
        let path = one.path().to_path_buf();
        drop(one);
        assert!(!path.exists());
    }
}
