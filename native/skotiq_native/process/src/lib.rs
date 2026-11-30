//! Running a program and learning how it exited, inside the Flutter/Dart host.
//!
//! On Unix the Dart VM collects its subprocesses with a plain `wait()` for as
//! long as one of them runs, and that collects any child of the process,
//! ours included: `Command::output()` then fails with `ECHILD` and the exit
//! status is lost. The host keeps such a child running all session (the mDNS
//! publisher), so on a Linux host most programs Rust runs are collected first.
//!
//! [`Program`] therefore runs the program under a small `/bin/sh` relay that
//! waits for it and writes its exit code to a pipe. Whoever collects the
//! relay, the code arrives. The relay and the program share their own
//! process group, which a timeout kills whole. On Windows the program runs
//! directly.

use std::ffi::OsStr;
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, ExitStatus, Output, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
#[cfg(unix)]
use std::sync::mpsc;
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

/// The relay: runs its arguments with stdin from /dev/null, then writes the
/// exit code to its own stdin, which is the status pipe.
#[cfg(unix)]
const RELAY_SCRIPT: &str = "\"$@\" </dev/null; echo \"$?\" >&0";

/// A program to run, resolved to its file when it is named.
pub struct Program {
    command: Command,
    path: PathBuf,
}

/// How a run ended when it was given a time limit.
#[derive(Debug)]
pub enum Finished {
    /// It exited; its exit status and everything it wrote.
    Exited(Output),
    /// It outlived the limit, and it and everything it started were killed.
    TimedOut,
    /// It was told to stop, and it and everything it started were killed.
    Stopped,
}

impl Program {
    /// The program `program`, looked up on `PATH` when it is a bare name; a
    /// program that cannot be found is [`io::ErrorKind::NotFound`] here.
    pub fn new(program: impl AsRef<OsStr>) -> io::Result<Self> {
        let path = resolve(program.as_ref())?;
        Ok(Self {
            command: relay_command(&path),
            path,
        })
    }

    /// The file that runs.
    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn arg(&mut self, arg: impl AsRef<OsStr>) -> &mut Self {
        self.command.arg(arg);
        self
    }

    pub fn args<I, S>(&mut self, args: I) -> &mut Self
    where
        I: IntoIterator<Item = S>,
        S: AsRef<OsStr>,
    {
        self.command.args(args);
        self
    }

    pub fn env(&mut self, key: impl AsRef<OsStr>, value: impl AsRef<OsStr>) -> &mut Self {
        self.command.env(key, value);
        self
    }

    pub fn current_dir(&mut self, dir: impl AsRef<Path>) -> &mut Self {
        self.command.current_dir(dir);
        self
    }

    /// Start it, with stdout and stderr captured and stdin empty.
    pub fn spawn(mut self) -> io::Result<Running> {
        self.command.stdout(Stdio::piped()).stderr(Stdio::piped());
        #[cfg(unix)]
        let (status_reader, status_writer) = io::pipe()?;
        #[cfg(unix)]
        {
            use std::os::unix::process::CommandExt;
            self.command
                .stdin(Stdio::from(status_writer))
                .process_group(0);
        }
        #[cfg(not(unix))]
        self.command.stdin(Stdio::null());
        let mut child = self.command.spawn()?;
        // The parent's copy of the write end went into the spawned Command
        // and is dropped with it here, so the pipe ends when the relay does.
        drop(self.command);
        let stdout = drain(child.stdout.take());
        let stderr = drain(child.stderr.take());
        #[cfg(unix)]
        let exit = {
            let (tx, rx) = mpsc::channel();
            std::thread::spawn(move || {
                let mut reader = status_reader;
                let mut text = String::new();
                let code = match reader.read_to_string(&mut text) {
                    Ok(_) => text.trim().parse::<i32>().ok(),
                    Err(_) => None,
                };
                if tx.send(code).is_err() {
                    tracing::debug!("A program's exit code arrived after its waiter gave up");
                }
            });
            rx
        };
        Ok(Running {
            child,
            #[cfg(unix)]
            exit,
            stdout,
            stderr,
        })
    }

    /// Start a program that runs on its own (a GUI application), with no
    /// input or output and nothing waiting for it.
    pub fn launch(mut self) -> io::Result<()> {
        self.command
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        #[cfg(unix)]
        {
            use std::os::unix::process::CommandExt;
            self.command.process_group(0);
        }
        self.command.spawn().map(drop)
    }

    /// Run it to its exit.
    pub fn output(self) -> io::Result<Output> {
        match self.spawn()?.wait(None)? {
            Finished::Exited(output) => Ok(output),
            Finished::TimedOut | Finished::Stopped => Err(io::Error::other(
                "a run with no time limit and no stop ended early",
            )),
        }
    }

    /// Run it, killing it if it is still running after `limit`.
    pub fn output_within(self, limit: Duration) -> io::Result<Finished> {
        self.spawn()?.wait(Some(limit))
    }
}

/// A program that was started.
pub struct Running {
    child: Child,
    /// The exit code the relay reports; `None` when it ended without one.
    #[cfg(unix)]
    exit: mpsc::Receiver<Option<i32>>,
    stdout: JoinHandle<Vec<u8>>,
    stderr: JoinHandle<Vec<u8>>,
}

impl Running {
    /// The process group the program runs in (Unix); a group kill reaches
    /// everything it started.
    pub fn process_group(&self) -> u32 {
        self.child.id()
    }

    /// Wait for it to exit, up to `limit` when given. A program a signal
    /// ended reads as exit code 128 + the signal, as a shell reports it.
    pub fn wait(self, limit: Option<Duration>) -> io::Result<Finished> {
        self.wait_or_stop(limit, &AtomicBool::new(false))
    }

    /// [`Running::wait`], also killing the program once `stop` is set.
    pub fn wait_or_stop(
        mut self,
        limit: Option<Duration>,
        stop: &AtomicBool,
    ) -> io::Result<Finished> {
        let deadline = limit.map(|limit| Instant::now() + limit);
        let status = loop {
            if let Some(status) = self.exited()? {
                break status;
            }
            let ended = if stop.load(Ordering::Relaxed) {
                Some(Finished::Stopped)
            } else if deadline.is_some_and(|deadline| Instant::now() >= deadline) {
                Some(Finished::TimedOut)
            } else {
                None
            };
            if let Some(ended) = ended {
                self.kill();
                // The output readers are not joined: something the program
                // started may still hold a copy of its pipes.
                return Ok(ended);
            }
        };
        Ok(Finished::Exited(Output {
            status,
            stdout: self.stdout.join().unwrap_or_else(|_| Vec::new()),
            stderr: self.stderr.join().unwrap_or_else(|_| Vec::new()),
        }))
    }

    /// Its exit status once it has one, waiting up to one poll interval.
    #[cfg(unix)]
    fn exited(&mut self) -> io::Result<Option<ExitStatus>> {
        use std::os::unix::process::ExitStatusExt;
        let code = match self.exit.recv_timeout(POLL) {
            Err(mpsc::RecvTimeoutError::Timeout) => return Ok(None),
            Ok(code) => code,
            Err(mpsc::RecvTimeoutError::Disconnected) => None,
        };
        reap(&mut self.child);
        match code {
            Some(code) => Ok(Some(ExitStatus::from_raw((code & 0xff) << 8))),
            None => Err(io::Error::other(
                "the program's relay ended without reporting an exit code",
            )),
        }
    }

    #[cfg(not(unix))]
    fn exited(&mut self) -> io::Result<Option<ExitStatus>> {
        let status = self.child.try_wait()?;
        if status.is_none() {
            std::thread::sleep(POLL);
        }
        Ok(status)
    }

    /// Kill the program and everything it started, then collect the relay.
    #[cfg(unix)]
    fn kill(&mut self) {
        kill_group(self.child.id());
        reap(&mut self.child);
    }

    /// Kill the program, then collect it.
    #[cfg(not(unix))]
    fn kill(&mut self) {
        if let Err(error) = self.child.kill() {
            tracing::warn!("Killing pid {} failed: {error}", self.child.id());
        }
        if let Err(error) = self.child.wait() {
            tracing::warn!("Collecting pid {} failed: {error}", self.child.id());
        }
    }
}

/// How often a wait looks at its time limit and its stop flag.
const POLL: Duration = Duration::from_millis(25);

/// Kill the process group `group`, the relay and all the program started.
#[cfg(unix)]
fn kill_group(group: u32) {
    let Ok(group) = libc::pid_t::try_from(group) else {
        return;
    };
    // SAFETY: kill(2) takes no pointers; a negative target names a group.
    unsafe {
        libc::kill(-group, libc::SIGKILL);
    }
}

/// Collect the relay unless the host's reaper already did.
#[cfg(unix)]
fn reap(child: &mut Child) {
    if let Err(error) = child.wait() {
        if error.raw_os_error() != Some(libc::ECHILD) {
            // A relay left uncollected is a zombie until the host exits.
            tracing::warn!("Collecting the relay of pid {} failed: {error}", child.id());
        }
    }
}

fn drain(pipe: Option<impl Read + Send + 'static>) -> JoinHandle<Vec<u8>> {
    std::thread::spawn(move || {
        let mut bytes = Vec::new();
        if let Some(mut pipe) = pipe {
            if let Err(error) = pipe.read_to_end(&mut bytes) {
                tracing::debug!("Reading a program's output stopped early: {error}");
            }
        }
        bytes
    })
}

#[cfg(unix)]
fn relay_command(path: &Path) -> Command {
    let mut command = Command::new("/bin/sh");
    command.arg("-c").arg(RELAY_SCRIPT).arg("sh").arg(path);
    command
}

#[cfg(not(unix))]
fn relay_command(path: &Path) -> Command {
    Command::new(path)
}

/// The file `program` names: itself when it has a directory part, else the
/// first match on `PATH`.
fn resolve(program: &OsStr) -> io::Result<PathBuf> {
    let named = Path::new(program);
    if named.components().count() > 1 || named.is_absolute() {
        return if named.is_file() {
            Ok(named.to_path_buf())
        } else {
            Err(not_found(program))
        };
    }
    let Some(path) = std::env::var_os("PATH") else {
        return Err(not_found(program));
    };
    for dir in std::env::split_paths(&path) {
        for candidate in candidates(&dir, program) {
            if is_executable(&candidate) {
                return Ok(candidate);
            }
        }
    }
    Err(not_found(program))
}

#[cfg(unix)]
fn candidates(dir: &Path, program: &OsStr) -> Vec<PathBuf> {
    vec![dir.join(program)]
}

#[cfg(not(unix))]
fn candidates(dir: &Path, program: &OsStr) -> Vec<PathBuf> {
    let mut with_exe = program.to_os_string();
    with_exe.push(".exe");
    vec![dir.join(program), dir.join(with_exe)]
}

#[cfg(unix)]
fn is_executable(path: &Path) -> bool {
    use std::os::unix::fs::PermissionsExt;
    path.metadata()
        .is_ok_and(|meta| meta.is_file() && meta.permissions().mode() & 0o111 != 0)
}

#[cfg(not(unix))]
fn is_executable(path: &Path) -> bool {
    path.is_file()
}

fn not_found(program: &OsStr) -> io::Error {
    io::Error::new(
        io::ErrorKind::NotFound,
        format!("{} was not found", program.to_string_lossy()),
    )
}
