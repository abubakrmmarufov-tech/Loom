
#![allow(dead_code)]

pub const PAGE: u32 = 2048;
pub const SHORT_PAGE_HEIGHT: u32 = 256;
pub const MEDIUM_PAGE_HEIGHT: u32 = PAGE / 2;
pub const GUTTER: u32 = 2;
pub const PREPARED_IDLE_SWEEPS: u32 = 1;
pub const PREPARED_COPY_CAP: usize = 32;

pub fn padded(extent: u32) -> u32 {
    extent.saturating_add(2 * GUTTER)
}

pub fn scratch_page_height(padded_height: u32) -> u32 {
    if padded_height <= SHORT_PAGE_HEIGHT {
        SHORT_PAGE_HEIGHT
    } else if padded_height <= MEDIUM_PAGE_HEIGHT {
        MEDIUM_PAGE_HEIGHT
    } else {
        PAGE
    }
}

pub fn scratch_page_bytes(height: u32) -> usize {
    PAGE as usize * height as usize * 4
}

pub fn scratch_reuse_heights(needed: u32) -> [u32; 3] {
    [
        needed,
        if needed < MEDIUM_PAGE_HEIGHT {
            MEDIUM_PAGE_HEIGHT
        } else {
            0
        },
        if needed < PAGE { PAGE } else { 0 },
    ]
}

pub fn scratch_page_fits(allocated: u32, needed: u32) -> bool {
    allocated >= needed && allocated <= PAGE
}

pub fn oversized_scratch_bytes(allocated: u32, padded_height: u32) -> usize {
    let needed = scratch_page_height(padded_height);
    if allocated > needed {
        scratch_page_bytes(allocated) - scratch_page_bytes(needed)
    } else {
        0
    }
}

pub fn pixmap_bytes(width: u32, height: u32) -> usize {
    width as usize * height as usize * 4
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn short_slots_use_quarter_megabyte_pages() {
        assert_eq!(scratch_page_height(padded(32)), SHORT_PAGE_HEIGHT);
        assert_eq!(scratch_page_height(SHORT_PAGE_HEIGHT), SHORT_PAGE_HEIGHT);
        assert_eq!(scratch_page_bytes(SHORT_PAGE_HEIGHT), 2 * 1024 * 1024);
        assert_eq!(scratch_page_bytes(PAGE), 16 * 1024 * 1024);
    }

    #[test]
    fn medium_and_tall_slots_keep_their_page_heights() {
        assert_eq!(scratch_page_height(SHORT_PAGE_HEIGHT + 1), MEDIUM_PAGE_HEIGHT);
        assert_eq!(scratch_page_height(padded(580)), MEDIUM_PAGE_HEIGHT);
        assert_eq!(scratch_page_height(MEDIUM_PAGE_HEIGHT + 1), PAGE);
        assert_eq!(scratch_page_bytes(MEDIUM_PAGE_HEIGHT), 8 * 1024 * 1024);
    }

    #[test]
    fn overflowing_short_pages_cost_two_megabytes_each() {
        let before = scratch_page_bytes(SHORT_PAGE_HEIGHT) + scratch_page_bytes(MEDIUM_PAGE_HEIGHT);
        let after = scratch_page_bytes(SHORT_PAGE_HEIGHT) * 2;
        assert_eq!(before, 10 * 1024 * 1024);
        assert_eq!(after, 4 * 1024 * 1024);
        assert_eq!(before - after, 6 * 1024 * 1024);
    }

    #[test]
    fn unused_prepared_images_are_not_kept_across_idle_sweeps() {
        assert_eq!(PREPARED_IDLE_SWEEPS, 1);
        assert_eq!(PREPARED_COPY_CAP, 32);
        let copies_before = PREPARED_COPY_CAP * pixmap_bytes(512, 512);
        let copies_after = pixmap_bytes(512, 512);
        assert_eq!(copies_before, 32 * 1024 * 1024);
        assert_eq!(copies_after, 1024 * 1024);
    }

    #[test]
    fn overflowing_medium_pages_cost_eight_megabytes_each() {
        let needed = scratch_page_height(padded(580));
        assert_eq!(needed, MEDIUM_PAGE_HEIGHT);
        let before = scratch_page_bytes(MEDIUM_PAGE_HEIGHT) + scratch_page_bytes(PAGE);
        let after = scratch_page_bytes(MEDIUM_PAGE_HEIGHT) * 2;
        assert_eq!(before, 24 * 1024 * 1024);
        assert_eq!(after, 16 * 1024 * 1024);
        assert_eq!(before - after, 8 * 1024 * 1024);
        assert_eq!(oversized_scratch_bytes(PAGE, padded(580)), 8 * 1024 * 1024);
    }

    #[test]
    fn scratch_reuse_prefers_the_smallest_fitting_page() {
        assert_eq!(
            scratch_reuse_heights(SHORT_PAGE_HEIGHT),
            [SHORT_PAGE_HEIGHT, MEDIUM_PAGE_HEIGHT, PAGE]
        );
        assert_eq!(
            scratch_reuse_heights(MEDIUM_PAGE_HEIGHT),
            [MEDIUM_PAGE_HEIGHT, 0, PAGE]
        );
        assert_eq!(scratch_reuse_heights(PAGE), [PAGE, 0, 0]);
        assert!(scratch_page_fits(MEDIUM_PAGE_HEIGHT, SHORT_PAGE_HEIGHT));
        assert!(!scratch_page_fits(SHORT_PAGE_HEIGHT, MEDIUM_PAGE_HEIGHT));
    }

    #[test]
    fn four_overflowing_medium_pages_drop_thirty_two_megabytes() {
        let pages = 4;
        let before = scratch_page_bytes(MEDIUM_PAGE_HEIGHT) + pages * scratch_page_bytes(PAGE);
        let after = (pages + 1) * scratch_page_bytes(MEDIUM_PAGE_HEIGHT);
        assert_eq!(before, 72 * 1024 * 1024);
        assert_eq!(after, 40 * 1024 * 1024);
        assert_eq!(before - after, 32 * 1024 * 1024);
    }

    #[test]
    fn multi_shelf_short_slots_need_the_used_page_height() {
        let shelf = padded(200);
        assert_eq!(shelf, 204);
        assert_eq!(scratch_page_height(shelf), SHORT_PAGE_HEIGHT);
        let used = shelf * 2;
        assert_eq!(used, 408);
        assert_eq!(scratch_page_height(used), MEDIUM_PAGE_HEIGHT);
        assert!(scratch_page_fits(MEDIUM_PAGE_HEIGHT, used));
        assert!(!scratch_page_fits(SHORT_PAGE_HEIGHT, used));
    }

    #[test]
    fn short_slots_do_not_keep_a_sixteen_megabyte_page() {
        let before = scratch_page_bytes(PAGE);
        let after = scratch_page_bytes(SHORT_PAGE_HEIGHT);
        assert_eq!(before, 16 * 1024 * 1024);
        assert_eq!(after, 2 * 1024 * 1024);
        assert_eq!(oversized_scratch_bytes(PAGE, padded(200)), 14 * 1024 * 1024);
        assert_eq!(
            oversized_scratch_bytes(MEDIUM_PAGE_HEIGHT, padded(200)),
            6 * 1024 * 1024
        );
    }
}
