use crate::{settings::Settings, Problem};
use std::{
    fs, io,
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    time::{Duration, Instant},
};

/// How long the app gets to finish what it is doing when the window is closed.
const PATIENCE: Duration = Duration::from_secs(5);
const LARGEST_LOG: u64 = 5 * 1024 * 1024;

/// Where the app's program and files are: in the bundle, or in the project while it is developed.
#[derive(Debug)]
pub struct Place {
    pub program: PathBuf,
    /// The folder with the app's `public/`, where it is started.
    pub folder: PathBuf,
    pub assets: Option<PathBuf>,
    pub development: bool,
}

impl Place {
    pub fn find(settings: &Settings, resources: PathBuf) -> Result<Self, Problem> {
        #[cfg(debug_assertions)]
        if let Some(program) = std::env::var_os("AZU_NATIVE_PROGRAM") {
            // `azu dev`: a debug build of the shell runs the project's own program. An installed app never reads this.
            let folder = std::env::current_dir()?;
            return Ok(Self {
                program: program.into(),
                assets: settings.assets.as_ref().map(|name| folder.join(name)),
                folder,
                development: true,
            });
        }
        let program = std::env::current_exe()?.with_file_name(&settings.server);
        let folder = resources.join("app");
        Ok(Self { program, folder, assets: settings.assets.as_ref().map(|name| resources.join(name)), development: false })
    }
}

pub struct Addresses<'a> {
    pub socket: &'a Path,
    pub bridge: &'a Path,
    pub data: &'a Path,
}

/// Starts the app. Its output goes to *log*, and to the terminal in development.
///
/// Call it on the main thread: Linux ends the app when the thread that started it ends.
pub fn start(place: &Place, settings: &Settings, addresses: &Addresses, log: &Path) -> io::Result<Child> {
    let mut command = Command::new(&place.program);
    command.args(&settings.arguments).current_dir(if place.folder.is_dir() { &place.folder } else { addresses.data });
    command.env("AZU_NATIVE_SOCKET", addresses.socket).env("AZU_NATIVE_BRIDGE", addresses.bridge).env("AZU_NATIVE_DATA", addresses.data);
    command.env_remove("AZU_NATIVE_PROGRAM").stdin(Stdio::null());
    if place.development {
        command.env("AZU_NATIVE_DEV", "true");
    } else {
        let output = open_log(log)?;
        command.env_remove("AZU_NATIVE_DEV").stdout(output.try_clone()?).stderr(output);
    }
    end_with_shell(&mut command);
    command.spawn()
}

fn open_log(log: &Path) -> io::Result<fs::File> {
    use std::os::unix::fs::OpenOptionsExt;
    if let Some(folder) = log.parent() {
        crate::files::private_dir(folder)?;
    }
    if fs::metadata(log).is_ok_and(|file| file.len() > LARGEST_LOG) {
        fs::rename(log, log.with_extension("old.log"))?;
    }
    fs::OpenOptions::new().append(true).create(true).mode(0o600).open(log)
}

/// macOS has no such signal; there the app stops when the bridge closes.
#[cfg(target_os = "linux")]
fn end_with_shell(command: &mut Command) {
    use std::os::unix::process::CommandExt;
    let shell = std::process::id();
    // SAFETY: only async-signal-safe calls between fork and exec
    unsafe {
        command.pre_exec(move || {
            if libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGTERM) != 0 {
                return Err(io::Error::last_os_error());
            }
            // the shell may have ended before the signal was asked for
            if libc::getppid() as u32 != shell {
                Err(io::Error::from_raw_os_error(libc::ESRCH))
            } else {
                Ok(())
            }
        });
    }
}

#[cfg(not(target_os = "linux"))]
fn end_with_shell(_: &mut Command) {}

/// Asks the app to stop, waits, and ends it when it does not.
pub fn stop(child: &mut Child) {
    // SAFETY: the child was not waited for, so its id is still its own
    if matches!(child.try_wait(), Ok(None)) {
        unsafe { libc::kill(child.id() as libc::pid_t, libc::SIGTERM) };
    }
    let started = Instant::now();
    while matches!(child.try_wait(), Ok(None)) {
        if started.elapsed() > PATIENCE {
            let _ = child.kill();
            let _ = child.wait();
            return;
        }
        std::thread::sleep(Duration::from_millis(20));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn run(script: &str) -> (Child, tempfile::TempDir) {
        let home = tempfile::tempdir().unwrap();
        let place = Place { program: "/bin/sh".into(), folder: home.path().join("none"), assets: None, development: false };
        let settings = Settings { server: "sh".into(), arguments: vec!["-c".into(), script.into()], ..Default::default() };
        let addresses = Addresses { socket: Path::new("/s"), bridge: Path::new("/b"), data: home.path() };
        let child = start(&place, &settings, &addresses, &home.path().join("logs/app.log")).unwrap();
        (child, home)
    }

    #[test]
    fn the_app_is_told_its_addresses_and_its_output_is_kept() {
        let (mut child, home) = run("echo $AZU_NATIVE_SOCKET $AZU_NATIVE_BRIDGE; pwd; echo oops >&2; exit 3");
        assert_eq!(child.wait().unwrap().code(), Some(3));
        let log = fs::read_to_string(home.path().join("logs/app.log")).unwrap();
        assert!(log.starts_with("/s /b\n") && log.contains(&*home.path().to_string_lossy()) && log.ends_with("oops\n"), "{log}");
    }

    #[test]
    fn stopping_asks_first() {
        let (mut child, home) = run("trap 'echo bye; exit 0' TERM; echo up; while :; do sleep 0.05; done");
        let log = home.path().join("logs/app.log");
        while !fs::read_to_string(&log).unwrap().contains("up") {
            std::thread::sleep(Duration::from_millis(5))
        }
        stop(&mut child);
        assert!(fs::read_to_string(&log).unwrap().contains("bye"));
        stop(&mut child); // a second time does nothing
    }

    #[test]
    fn a_large_log_is_set_aside() {
        let home = tempfile::tempdir().unwrap();
        let log = home.path().join("app.log");
        fs::File::create(&log).unwrap().set_len(LARGEST_LOG + 1).unwrap();
        open_log(&log).unwrap();
        assert_eq!(fs::metadata(&log).unwrap().len(), 0);
        assert!(home.path().join("app.old.log").exists());
    }
}
