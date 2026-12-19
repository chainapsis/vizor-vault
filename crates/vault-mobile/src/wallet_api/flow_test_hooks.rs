//! Test-only pause points around wallet commands for S6c flow concurrency tests.
//! Every point is inert unless a test arms it; releasing always resets the slot.

use std::sync::{Condvar, Mutex, OnceLock};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Point {
    Prepare,
    Commit,
    Ack,
}

#[derive(Default)]
struct Pause {
    armed: bool,
    reached: bool,
    released: bool,
}

type PauseCell = (Mutex<Pause>, Condvar);

fn cell(point: Point) -> &'static PauseCell {
    static PREPARE: OnceLock<PauseCell> = OnceLock::new();
    static COMMIT: OnceLock<PauseCell> = OnceLock::new();
    static ACK: OnceLock<PauseCell> = OnceLock::new();
    match point {
        Point::Prepare => PREPARE.get_or_init(|| (Mutex::new(Pause::default()), Condvar::new())),
        Point::Commit => COMMIT.get_or_init(|| (Mutex::new(Pause::default()), Condvar::new())),
        Point::Ack => ACK.get_or_init(|| (Mutex::new(Pause::default()), Condvar::new())),
    }
}

pub(crate) fn arm(point: Point) {
    let (lock, _) = cell(point);
    *lock.lock().unwrap() = Pause {
        armed: true,
        reached: false,
        released: false,
    };
}

pub(crate) fn wait_reached(point: Point) {
    let (lock, ready) = cell(point);
    let mut guard = lock.lock().unwrap();
    while !guard.reached {
        guard = ready.wait(guard).unwrap();
    }
}

pub(crate) fn release(point: Point) {
    let (lock, ready) = cell(point);
    let mut guard = lock.lock().unwrap();
    guard.released = true;
    ready.notify_all();
}

pub(crate) fn pause(point: Point) {
    let (lock, ready) = cell(point);
    let mut guard = lock.lock().unwrap();
    if !guard.armed {
        return;
    }
    guard.reached = true;
    ready.notify_all();
    while !guard.released {
        guard = ready.wait(guard).unwrap();
    }
    *guard = Pause::default();
}
