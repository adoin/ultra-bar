//! Observe Explorer without rewriting its pins or undoing local unpins.
use super::*;
use notify::{RecommendedWatcher, RecursiveMode, Watcher};
use std::{
    collections::BTreeSet,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    thread::JoinHandle,
};

struct TaskbandWatch(HKEY, HANDLE);

impl Drop for TaskbandWatch {
    fn drop(&mut self) {
        unsafe {
            RegCloseKey(self.0);
            CloseHandle(self.1);
        }
    }
}

impl TaskbandWatch {
    fn arm(&self) -> bool {
        unsafe {
            RegNotifyChangeKeyValue(self.0, 0, REG_NOTIFY_CHANGE_LAST_SET, self.1, 1)
                == ERROR_SUCCESS
        }
    }

    fn open() -> Option<Self> {
        unsafe {
            let mut key = null_mut();
            if RegOpenKeyExW(
                HKEY_CURRENT_USER,
                wide(TASKBAND).as_ptr(),
                0,
                KEY_NOTIFY,
                &mut key,
            ) != ERROR_SUCCESS
            {
                return None;
            }
            let event = CreateEventW(null(), 0, 0, null());
            if event.is_null() {
                RegCloseKey(key);
                return None;
            }
            let watch = Self(key, event);
            watch.arm().then_some(watch)
        }
    }
}

fn watch_links(root: &Path, dirty: Arc<AtomicBool>) -> notify::Result<RecommendedWatcher> {
    let mut watcher = notify::recommended_watcher(move |event: notify::Result<notify::Event>| {
        if !matches!(event, Ok(e) if matches!(e.kind, notify::EventKind::Access(_))) {
            dirty.store(true, Ordering::Release);
        }
    })?;
    watcher.watch(root, RecursiveMode::NonRecursive)?;
    Ok(watcher)
}

fn key(pin: &Shortcut) -> String {
    if crate::script_shortcuts::is_script(&pin.executable) {
        normalize(&pin.launch)
    } else {
        normalize(&pin.executable)
    }
}

pub struct PinWatch {
    _links: Option<RecommendedWatcher>,
    registry: Option<TaskbandWatch>,
    dirty: Arc<AtomicBool>,
    pending: Option<JoinHandle<(Vec<Shortcut>, Vec<String>)>>,
    known: Option<BTreeSet<String>>,
    retry: bool,
}

fn snapshot_file() -> Result<PathBuf> {
    Ok(crate::data_paths::root()?.join("cache/system-pins.json"))
}

fn additions<'a>(
    known: &'a BTreeSet<String>,
    pins: Vec<Shortcut>,
) -> impl Iterator<Item = Shortcut> + 'a {
    pins.into_iter().filter(|pin| !known.contains(&key(pin)))
}

impl PinWatch {
    pub fn start() -> Self {
        let dirty = Arc::new(AtomicBool::new(false));
        let links = pin_directory().and_then(|path| {
            watch_links(&path, dirty.clone())
                .map_err(|error| eprintln!("[system-pins] {error}"))
                .ok()
        });
        let registry = TaskbandWatch::open();
        let known = snapshot_file()
            .ok()
            .and_then(|path| std::fs::read(path).ok())
            .and_then(|bytes| serde_json::from_slice(&bytes).ok());
        let pending = std::thread::Builder::new()
            .name("system-pins".into())
            .spawn(read_system_pins)
            .ok();
        if pending.is_none() {
            dirty.store(true, Ordering::Release);
        }
        Self {
            _links: links,
            registry,
            dirty,
            pending,
            known,
            retry: false,
        }
    }

    // Drive from the existing one-second UI timer. Shell link resolution can
    // block on network targets, so only the final merge runs on this thread.
    pub fn poll(&mut self) -> Result<bool> {
        if let Some(watch) = &self.registry
            && unsafe { WaitForSingleObject(watch.1, 0) } == WAIT_OBJECT_0
        {
            if !watch.arm() {
                self.registry = TaskbandWatch::open();
            }
            self.dirty.store(true, Ordering::Release);
        }
        if let Some(job) = self.pending.as_ref() {
            if !job.is_finished() {
                return Ok(false);
            }
            let (pins, errors) = self
                .pending
                .take()
                .unwrap()
                .join()
                .map_err(|_| anyhow::anyhow!("读取系统固定项失败"))?;
            // Explorer can signal creation before it finishes writing a link.
            let result = self.merge(pins);
            self.retry = !self.retry && (!errors.is_empty() || result.is_err());
            if self.retry {
                self.dirty.store(true, Ordering::Release);
            }
            return result;
        }
        if self.dirty.swap(false, Ordering::AcqRel) {
            self.pending = Some(
                std::thread::Builder::new()
                    .name("system-pins".into())
                    .spawn(read_system_pins)?,
            );
        }
        Ok(false)
    }

    fn merge(&mut self, pins: Vec<Shortcut>) -> Result<bool> {
        let current: BTreeSet<_> = pins.iter().map(key).collect();
        let mut changed = false;
        if let Some(known) = &self.known {
            if *known == current {
                return Ok(false);
            }
            let mut next = load();
            let mut skipped = vec![];
            let added = additions(known, pins);
            if append_pins(&mut next, added, &mut skipped) > 0 {
                save_with_reason(&next, "system_pin_added")?;
                changed = true;
            }
            for error in skipped {
                eprintln!("[system-pins] {error}");
            }
        }
        // An existing Ultra Bar profile has no record of past local unpins.
        // Establish a baseline on migration instead of importing them again.
        self.known = Some(current.clone());
        if let Err(error) = save_snapshot(&current) {
            eprintln!("[system-pins] {error:#}");
        }
        Ok(changed)
    }
}

fn save_snapshot(current: &BTreeSet<String>) -> Result<()> {
    let path = snapshot_file()?;
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    std::fs::write(path, serde_json::to_vec(current)?)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn new_system_pins_append_without_restoring_local_unpins_or_duplicates() {
        let pin = |path: &str| Shortcut {
            name: path.into(),
            executable: path.into(),
            launch: path.into(),
        };
        let old = pin("C:/Apps/Removed.exe");
        let existing = pin("C:/Apps/Local.exe");
        let new = pin("appx:Family_0000000000000!App");
        let known = BTreeSet::from([key(&old)]);
        let mut local = vec![existing.clone()];
        let scan = vec![old, pin("c:/apps/LOCAL.exe"), new.clone(), new.clone()];
        assert_eq!(
            append_pins(&mut local, additions(&known, scan), &mut vec![]),
            1
        );
        assert_eq!(local, [existing, new]);
        assert_eq!(
            append_pins(&mut local, additions(&known, vec![]), &mut vec![]),
            0
        );
    }

    #[test]
    fn shell_link_creation_signals_the_watcher() {
        let root = PathBuf::from("D:/tmp/ultra-bar-taskbar-tests")
            .join(format!("watch-{}", std::process::id()));
        std::fs::create_dir_all(&root).unwrap();
        let dirty = Arc::new(AtomicBool::new(false));
        let watcher = watch_links(&root, dirty.clone()).unwrap();
        let link = root.join("project.lnk");
        std::fs::write(&link, b"test").unwrap();
        for _ in 0..100 {
            if dirty.load(Ordering::Acquire) {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(20));
        }
        drop(watcher);
        std::fs::remove_file(link).unwrap();
        std::fs::remove_dir(root).unwrap();
        assert!(dirty.load(Ordering::Acquire));
    }
}
