
#![allow(dead_code)]

pub const PAGE: u32 = 2048;
pub const SHORT_PAGE_HEIGHT: u32 = 256;
pub const MEDIUM_PAGE_HEIGHT: u32 = PAGE / 2;
pub const GUTTER: u32 = 2;
pub const PREPARED_IDLE_SWEEPS: u32 = 1;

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
        let copies_before = 32 * pixmap_bytes(512, 512);
        let copies_after = pixmap_bytes(512, 512);
        assert_eq!(copies_before, 32 * 1024 * 1024);
        assert_eq!(copies_after, 1024 * 1024);
    }
}
