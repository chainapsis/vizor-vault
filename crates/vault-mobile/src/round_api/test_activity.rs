use std::cell::Cell;

std::thread_local! {
    static COUNTS: Cell<(usize, usize, usize)> = const { Cell::new((0, 0, 0)) };
}

pub(super) fn protected_material() {
    COUNTS.with(|c| {
        let (r, s, k) = c.get();
        c.set((r + 1, s, k));
    });
}

pub(super) fn signing() {
    COUNTS.with(|c| {
        let (r, s, k) = c.get();
        c.set((r, s + 1, k));
    });
}

pub(super) fn commit() {
    COUNTS.with(|c| {
        let (r, s, k) = c.get();
        c.set((r, s, k + 1));
    });
}

pub(super) fn counts() -> (usize, usize, usize) {
    COUNTS.with(Cell::get)
}
