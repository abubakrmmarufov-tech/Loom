use android_activity::{AndroidApp, AndroidAppWaker};
use jni::{
    EnvUnowned, JavaVM, NativeMethod, jni_sig, jni_str,
    objects::{JClass, JIntArray, JLongArray, JObject, JString, JValue},
    refs::Global,
    sys::{jboolean, jint, jlong},
};
use safer_ffi::prelude::*;
use std::{
    cell::RefCell,
    collections::VecDeque,
    ffi::c_void,
    sync::{Arc, Mutex, OnceLock},
    time::Instant,
};

thread_local! {
    static DISPATCH_TEXT: RefCell<Vec<u8>> = const { RefCell::new(Vec::new()) };
}

pub fn set_dispatch_text(text: &str) {
    DISPATCH_TEXT.with_borrow_mut(|buf| {
        buf.clear();
        buf.extend_from_slice(text.as_bytes());
    });
}

#[unsafe(no_mangle)]
pub extern "C" fn loom_android_ime_text_len() -> u32 {
    DISPATCH_TEXT.with_borrow(|buf| buf.len() as u32)
}

#[unsafe(no_mangle)]
pub extern "C" fn loom_android_ime_text_byte(index: u32) -> u8 {
    DISPATCH_TEXT.with_borrow(|buf| buf.get(index as usize).copied().unwrap_or(0))
}

pub enum ImeCommand {
    Batch {
        session: u64,
        begin: bool,
        seq: u64,
        at: Instant,
    },
    Compose {
        session: u64,
        text: String,
        cursor: i32,
        seq: u64,
        at: Instant,
    },
    Commit {
        session: u64,
        text: String,
        cursor: i32,
        seq: u64,
        at: Instant,
    },
    ComposeRegion {
        session: u64,
        start: i32,
        end: i32,
        seq: u64,
        at: Instant,
    },
    FinishCompose {
        session: u64,
        seq: u64,
        at: Instant,
    },
    Selection {
        session: u64,
        start: i32,
        end: i32,
        seq: u64,
        at: Instant,
    },
    Replace {
        session: u64,
        start: i32,
        end: i32,
        text: String,
        cursor: i32,
        seq: u64,
        at: Instant,
    },
    Delete {
        session: u64,
        before: i32,
        after: i32,
        code_points: bool,
        seq: u64,
        at: Instant,
    },
    Action {
        session: u64,
        action: u32,
        seq: u64,
        at: Instant,
    },
    Dismiss {
        session: u64,
        seq: u64,
        at: Instant,
    },
}

struct ImeShared {
    waker: Option<AndroidAppWaker>,
    activity: Option<Arc<Global<JObject<'static>>>>,
    active_session: u64,
    flags: u32,
    limit: usize,
    text: String,
    sel_start: usize,
    sel_end: usize,
    comp_start: i32,
    comp_end: i32,
    batch_depth: u32,
    commits: u64,
    edit_seq: u64,
    presented_seq: u64,
    last_edit_us: u64,
    last_submit_us: u64,
    stale_rejected: u64,
    queue: VecDeque<ImeCommand>,
}

impl Default for ImeShared {
    fn default() -> Self {
        Self {
            waker: None,
            activity: None,
            active_session: 0,
            flags: 0,
            limit: 0,
            text: String::new(),
            sel_start: 0,
            sel_end: 0,
            comp_start: -1,
            comp_end: -1,
            batch_depth: 0,
            commits: 0,
            edit_seq: 0,
            presented_seq: 0,
            last_edit_us: 0,
            last_submit_us: 0,
            stale_rejected: 0,
            queue: VecDeque::new(),
        }
    }
}

static STATE: OnceLock<Mutex<ImeShared>> = OnceLock::new();

fn state() -> &'static Mutex<ImeShared> {
    STATE.get_or_init(|| Mutex::new(ImeShared::default()))
}

fn utf16_len(text: &str) -> usize {
    text.encode_utf16().count()
}

fn is_cluster_extender(c: char) -> bool {
    let u = c as u32;
    matches!(
        u,
        0x0300..=0x036F
            | 0x1AB0..=0x1AFF
            | 0x1DC0..=0x1DFF
            | 0x20D0..=0x20FF
            | 0xFE00..=0xFE0F
            | 0xFE20..=0xFE2F
            | 0x1F3FB..=0x1F3FF
            | 0xE0100..=0xE01EF
            | 0x200D
    )
}

fn is_regional_indicator(c: char) -> bool {
    matches!(c as u32, 0x1F1E6..=0x1F1FF)
}

fn cluster_boundaries(text: &str) -> Vec<(usize, usize)> {
    let mut out = vec![(0, 0)];
    let chars: Vec<(usize, char)> = text.char_indices().collect();
    let mut i = 0;
    let mut u16_pos = 0;
    while i < chars.len() {
        let (_, first) = chars[i];
        u16_pos += first.len_utf16();
        i += 1;
        if is_regional_indicator(first) && i < chars.len() && is_regional_indicator(chars[i].1) {
            u16_pos += chars[i].1.len_utf16();
            i += 1;
        }
        while i < chars.len() {
            let next = chars[i].1;
            if next == '\u{200D}' {
                u16_pos += next.len_utf16();
                i += 1;
                if i < chars.len() {
                    u16_pos += chars[i].1.len_utf16();
                    i += 1;
                }
            } else if is_cluster_extender(next) {
                u16_pos += next.len_utf16();
                i += 1;
            } else {
                break;
            }
        }
        let byte_end = if i < chars.len() {
            chars[i].0
        } else {
            text.len()
        };
        out.push((byte_end, u16_pos));
    }
    out
}

fn snap_cluster_byte(text: &str, target_u16: usize, round_up: bool) -> (usize, usize) {
    let bounds = cluster_boundaries(text);
    for window in bounds.windows(2) {
        let (b0, u0) = window[0];
        let (b1, u1) = window[1];
        if target_u16 <= u0 {
            return (b0, u0);
        }
        if target_u16 < u1 {
            return if round_up { (b1, u1) } else { (b0, u0) };
        }
    }
    *bounds.last().unwrap_or(&(0, 0))
}

fn sanitize_text(raw: &str, multiline: bool, limit: usize, existing: &str, replacing_clusters: usize) -> String {
    let clean: String = raw
        .chars()
        .filter(|&c| c != '\r' && (c != '\n' || multiline))
        .collect();
    if limit == 0 {
        return clean;
    }
    let existing_clusters = cluster_boundaries(existing).len().saturating_sub(1);
    let room = limit.saturating_sub(existing_clusters.saturating_sub(replacing_clusters));
    let bounds = cluster_boundaries(&clean);
    let clean_clusters = bounds.len().saturating_sub(1);
    if clean_clusters <= room {
        clean
    } else {
        let cut = bounds[room].0;
        clean[..cut].to_owned()
    }
}

fn composing_span(shared: &ImeShared) -> Option<(usize, usize)> {
    if shared.comp_start >= 0 && shared.comp_end > shared.comp_start {
        Some((shared.comp_start as usize, shared.comp_end as usize))
    } else {
        None
    }
}

fn clamp_after_trim(pos: usize, start: usize, old_end: usize, new_end: usize) -> usize {
    if pos <= start {
        pos
    } else if pos >= old_end {
        pos - (old_end - new_end)
    } else {
        pos.min(new_end)
    }
}

fn finish_composing_shadow(shared: &mut ImeShared) {
    if let Some((start_u16, end_u16)) = composing_span(shared) {
        if shared.limit > 0 {
            let (start_b, start_aligned) = snap_cluster_byte(&shared.text, start_u16, false);
            let (end_b, end_aligned) = if start_u16 == end_u16 {
                (start_b, start_aligned)
            } else {
                let (eb, eu) = snap_cluster_byte(&shared.text, end_u16, true);
                (eb.max(start_b), eu.max(start_aligned))
            };
            let composing = shared.text[start_b..end_b].to_owned();
            let replacing_clusters = cluster_boundaries(&composing).len().saturating_sub(1);
            let multiline = (shared.flags & 1) != 0;
            let fitted = sanitize_text(
                &composing,
                multiline,
                shared.limit,
                &shared.text,
                replacing_clusters,
            );
            if fitted != composing {
                shared.text.replace_range(start_b..end_b, &fitted);
                let new_end = start_aligned + utf16_len(&fitted);
                shared.sel_start = clamp_after_trim(shared.sel_start, start_aligned, end_aligned, new_end);
                shared.sel_end = clamp_after_trim(shared.sel_end, start_aligned, end_aligned, new_end);
            }
        }
    }
    shared.comp_start = -1;
    shared.comp_end = -1;
}

fn replace_range_shadow(shared: &mut ImeShared, start_u16: usize, end_u16: usize, raw: &str, cursor: i32, composing: bool) {
    let lo_u16 = start_u16.min(end_u16);
    let hi_u16 = start_u16.max(end_u16);
    let (start_b, start_aligned_u16) = snap_cluster_byte(&shared.text, lo_u16, false);
    let (end_b, _) = if lo_u16 == hi_u16 {
        (start_b, start_aligned_u16)
    } else {
        let (eb, eu) = snap_cluster_byte(&shared.text, hi_u16, true);
        (eb.max(start_b), eu.max(start_aligned_u16))
    };
    let replacing_clusters = cluster_boundaries(&shared.text[start_b..end_b]).len().saturating_sub(1);
    let multiline = (shared.flags & 1) != 0;
    let insert = sanitize_text(
        raw,
        multiline,
        if composing { 0 } else { shared.limit },
        &shared.text,
        replacing_clusters,
    );
    let insert_u16 = utf16_len(&insert);
    shared.text.replace_range(start_b..end_b, &insert);
    if composing && insert_u16 > 0 {
        shared.comp_start = start_aligned_u16 as i32;
        shared.comp_end = (start_aligned_u16 + insert_u16) as i32;
    } else {
        shared.comp_start = -1;
        shared.comp_end = -1;
    }
    let total_u16 = utf16_len(&shared.text);
    let end_actual_u16 = start_aligned_u16 + insert_u16;
    let desired = if cursor > 0 {
        end_actual_u16.saturating_add((cursor - 1) as usize).min(total_u16)
    } else {
        start_aligned_u16.saturating_sub((-cursor) as usize)
    };
    let (_, pos_u16) = snap_cluster_byte(&shared.text, desired, cursor > 1);
    shared.sel_start = pos_u16;
    shared.sel_end = pos_u16;
}

fn adjust_composing_for_delete(shared: &mut ImeShared, del_start: usize, del_end: usize) {
    if shared.comp_start < 0 || shared.comp_end < shared.comp_start {
        return;
    }
    let cs = shared.comp_start as usize;
    let ce = shared.comp_end as usize;
    let removed = del_end - del_start;
    let ns = if cs <= del_start {
        cs
    } else if cs < del_end {
        del_start
    } else {
        cs - removed
    };
    let ne = if ce <= del_start {
        ce
    } else if ce < del_end {
        del_start
    } else {
        ce - removed
    };
    if ns < ne {
        shared.comp_start = ns as i32;
        shared.comp_end = ne as i32;
    } else {
        shared.comp_start = -1;
        shared.comp_end = -1;
    }
}

fn apply_shadow_delete(shared: &mut ImeShared, before: usize, after: usize, code_points: bool) {
    if before == 0 && after == 0 {
        return;
    }
    let lo = shared.sel_start.min(shared.sel_end);
    let hi = shared.sel_start.max(shared.sel_end);
    let (lo_b, lo_u16) = snap_cluster_byte(&shared.text, lo, false);
    let (hi_b, hi_u16) = snap_cluster_byte(&shared.text, hi, true);
    let total_u16 = utf16_len(&shared.text);

    let (after_end_b, after_end_u16) = if after == 0 {
        (hi_b, hi_u16)
    } else if code_points {
        let mut remaining = after;
        let mut idx = hi_b;
        for ch in shared.text[hi_b..].chars() {
            if remaining == 0 {
                break;
            }
            idx += ch.len_utf8();
            remaining -= 1;
        }
        snap_cluster_byte(&shared.text, utf16_len(&shared.text[..idx]), true)
    } else {
        snap_cluster_byte(&shared.text, hi_u16.saturating_add(after).min(total_u16), true)
    };

    if after_end_b > hi_b {
        shared.text.replace_range(hi_b..after_end_b, "");
        adjust_composing_for_delete(shared, hi_u16, after_end_u16);
    }

    let (before_start_b, before_start_u16) = if before == 0 {
        (lo_b, lo_u16)
    } else if code_points {
        let mut remaining = before;
        let mut idx = lo_b;
        for (bi, _) in shared.text[..lo_b].char_indices().rev() {
            if remaining == 0 {
                break;
            }
            idx = bi;
            remaining -= 1;
        }
        snap_cluster_byte(&shared.text, utf16_len(&shared.text[..idx]), false)
    } else {
        snap_cluster_byte(&shared.text, lo_u16.saturating_sub(before), false)
    };

    if lo_b > before_start_b {
        shared.text.replace_range(before_start_b..lo_b, "");
        let removed_u16 = lo_u16 - before_start_u16;
        shared.sel_start = shared.sel_start.saturating_sub(removed_u16);
        shared.sel_end = shared.sel_end.saturating_sub(removed_u16);
        adjust_composing_for_delete(shared, before_start_u16, lo_u16);
    }
    let max_u16 = utf16_len(&shared.text);
    shared.sel_start = shared.sel_start.min(max_u16);
    shared.sel_end = shared.sel_end.min(max_u16);
}

fn enqueue_command(session: jlong, build: impl FnOnce(&mut ImeShared, u64, u64, Instant) -> Option<ImeCommand>) -> bool {
    let waker = {
        let mut shared = state().lock().unwrap();
        let sid = session.max(0) as u64;
        if sid == 0 || sid != shared.active_session {
            shared.stale_rejected += 1;
            return false;
        }
        shared.edit_seq += 1;
        let seq = shared.edit_seq;
        let now = Instant::now();
        let Some(cmd) = build(&mut shared, sid, seq, now) else {
            shared.edit_seq -= 1;
            return false;
        };
        shared.queue.push_back(cmd);
        shared.waker.clone()
    };
    if let Some(waker) = waker {
        waker.wake();
    }
    true
}

extern "system" fn native_begin_batch<'local>(
    mut env: EnvUnowned<'local>,
    _class: JClass<'local>,
    session: jlong,
) -> jboolean {
    let outcome = env.with_env(|_env| -> jni::errors::Result<bool> {
        Ok(enqueue_command(session, |shared, sid, seq, at| {
            shared.batch_depth += 1;
            Some(ImeCommand::Batch {
                session: sid,
                begin: true,
                seq,
                at,
            })
        }))
    });
    matches!(outcome.into_outcome(), jni::Outcome::Ok(true))
}

extern "system" fn native_end_batch<'local>(
    mut env: EnvUnowned<'local>,
    _class: JClass<'local>,
    session: jlong,
) -> jboolean {
    let outcome = env.with_env(|_env| -> jni::errors::Result<bool> {
        Ok(enqueue_command(session, |shared, sid, seq, at| {
            shared.batch_depth = shared.batch_depth.saturating_sub(1);
            Some(ImeCommand::Batch {
                session: sid,
                begin: false,
                seq,
                at,
            })
        }))
    });
    matches!(outcome.into_outcome(), jni::Outcome::Ok(true))
}

extern "system" fn native_set_composing_text<'local>(
    mut env: EnvUnowned<'local>,
    _class: JClass<'local>,
    session: jlong,
    text: JString<'local>,
    cursor: jint,
) -> jboolean {
    let outcome = env.with_env(|_env| -> jni::errors::Result<bool> {
        let value = text.to_string();
        Ok(enqueue_command(session, |shared, sid, seq, at| {
            let (s, e) = if shared.comp_start >= 0 && shared.comp_end >= shared.comp_start {
                (shared.comp_start as usize, shared.comp_end as usize)
            } else {
                (shared.sel_start.min(shared.sel_end), shared.sel_start.max(shared.sel_end))
            };
            replace_range_shadow(shared, s, e, &value, cursor, true);
            Some(ImeCommand::Compose {
                session: sid,
                text: value,
                cursor,
                seq,
                at,
            })
        }))
    });
    matches!(outcome.into_outcome(), jni::Outcome::Ok(true))
}

extern "system" fn native_commit_text<'local>(
    mut env: EnvUnowned<'local>,
    _class: JClass<'local>,
    session: jlong,
    text: JString<'local>,
    cursor: jint,
) -> jboolean {
    let outcome = env.with_env(|_env| -> jni::errors::Result<bool> {
        let value = text.to_string();
        Ok(enqueue_command(session, |shared, sid, seq, at| {
            let (s, e) = if shared.comp_start >= 0 && shared.comp_end >= shared.comp_start {
                (shared.comp_start as usize, shared.comp_end as usize)
            } else {
                (shared.sel_start.min(shared.sel_end), shared.sel_start.max(shared.sel_end))
            };
            replace_range_shadow(shared, s, e, &value, cursor, false);
            Some(ImeCommand::Commit {
                session: sid,
                text: value,
                cursor,
                seq,
                at,
            })
        }))
    });
    matches!(outcome.into_outcome(), jni::Outcome::Ok(true))
}

extern "system" fn native_set_composing_region<'local>(
    mut env: EnvUnowned<'local>,
    _class: JClass<'local>,
    session: jlong,
    start: jint,
    end: jint,
) -> jboolean {
    let outcome = env.with_env(|_env| -> jni::errors::Result<bool> {
        Ok(enqueue_command(session, |shared, sid, seq, at| {
            let total = utf16_len(&shared.text);
            let a = start.max(0).min(total as i32) as usize;
            let b = end.max(0).min(total as i32) as usize;
            let lo = a.min(b);
            let hi = a.max(b);
            if lo == hi {
                finish_composing_shadow(shared);
            } else {
                let (_, s) = snap_cluster_byte(&shared.text, lo, false);
                let (_, e) = snap_cluster_byte(&shared.text, hi, true);
                shared.comp_start = s as i32;
                shared.comp_end = e.max(s) as i32;
            }
            Some(ImeCommand::ComposeRegion {
                session: sid,
                start,
                end,
                seq,
                at,
            })
        }))
    });
    matches!(outcome.into_outcome(), jni::Outcome::Ok(true))
}

extern "system" fn native_finish_composing_text<'local>(
    mut env: EnvUnowned<'local>,
    _class: JClass<'local>,
    session: jlong,
) -> jboolean {
    let outcome = env.with_env(|_env| -> jni::errors::Result<bool> {
        Ok(enqueue_command(session, |shared, sid, seq, at| {
            finish_composing_shadow(shared);
            Some(ImeCommand::FinishCompose {
                session: sid,
                seq,
                at,
            })
        }))
    });
    matches!(outcome.into_outcome(), jni::Outcome::Ok(true))
}

extern "system" fn native_set_selection<'local>(
    mut env: EnvUnowned<'local>,
    _class: JClass<'local>,
    session: jlong,
    start: jint,
    end: jint,
) -> jboolean {
    let outcome = env.with_env(|_env| -> jni::errors::Result<bool> {
        Ok(enqueue_command(session, |shared, sid, seq, at| {
            let total = utf16_len(&shared.text);
            let a = start.max(0).min(total as i32) as usize;
            let b = end.max(0).min(total as i32) as usize;
            if a == b {
                let (_, p) = snap_cluster_byte(&shared.text, a, false);
                shared.sel_start = p;
                shared.sel_end = p;
            } else if a < b {
                let (_, s) = snap_cluster_byte(&shared.text, a, false);
                let (_, e) = snap_cluster_byte(&shared.text, b, true);
                shared.sel_start = s;
                shared.sel_end = e.max(s);
            } else {
                let (_, s) = snap_cluster_byte(&shared.text, b, false);
                let (_, e) = snap_cluster_byte(&shared.text, a, true);
                shared.sel_start = s;
                shared.sel_end = e.max(s);
            }
            Some(ImeCommand::Selection {
                session: sid,
                start,
                end,
                seq,
                at,
            })
        }))
    });
    matches!(outcome.into_outcome(), jni::Outcome::Ok(true))
}

extern "system" fn native_replace_text<'local>(
    mut env: EnvUnowned<'local>,
    _class: JClass<'local>,
    session: jlong,
    start: jint,
    end: jint,
    text: JString<'local>,
    cursor: jint,
) -> jboolean {
    let outcome = env.with_env(|_env| -> jni::errors::Result<bool> {
        let value = text.to_string();
        Ok(enqueue_command(session, |shared, sid, seq, at| {
            finish_composing_shadow(shared);
            let total = utf16_len(&shared.text);
            let s = start.max(0).min(total as i32) as usize;
            let e = end.max(0).min(total as i32) as usize;
            replace_range_shadow(shared, s, e, &value, cursor, false);
            Some(ImeCommand::Replace {
                session: sid,
                start,
                end,
                text: value,
                cursor,
                seq,
                at,
            })
        }))
    });
    matches!(outcome.into_outcome(), jni::Outcome::Ok(true))
}

extern "system" fn native_delete_surrounding_text<'local>(
    mut env: EnvUnowned<'local>,
    _class: JClass<'local>,
    session: jlong,
    before: jint,
    after: jint,
    code_points: jboolean,
) -> jboolean {
    let outcome = env.with_env(|_env| -> jni::errors::Result<bool> {
        if before < 0 || after < 0 {
            return Ok(false);
        }
        Ok(enqueue_command(session, |shared, sid, seq, at| {
            apply_shadow_delete(shared, before as usize, after as usize, code_points);
            Some(ImeCommand::Delete {
                session: sid,
                before,
                after,
                code_points,
                seq,
                at,
            })
        }))
    });
    matches!(outcome.into_outcome(), jni::Outcome::Ok(true))
}

extern "system" fn native_perform_action<'local>(
    mut env: EnvUnowned<'local>,
    _class: JClass<'local>,
    session: jlong,
    action: jint,
) -> jboolean {
    let outcome = env.with_env(|_env| -> jni::errors::Result<bool> {
        Ok(enqueue_command(session, |shared, sid, seq, at| {
            let code = action.max(0) as u32;
            if code == 101 {
                let lo = shared.sel_start.min(shared.sel_end);
                let hi = shared.sel_start.max(shared.sel_end);
                if lo < hi {
                    replace_range_shadow(shared, lo, hi, "", 1, false);
                } else {
                    apply_shadow_delete(shared, 1, 0, false);
                }
            } else if code == 102 {
                let lo = shared.sel_start.min(shared.sel_end);
                let hi = shared.sel_start.max(shared.sel_end);
                if lo < hi {
                    replace_range_shadow(shared, lo, hi, "", 1, false);
                } else {
                    apply_shadow_delete(shared, 0, 1, false);
                }
            } else if code == 100 && (shared.flags & 1) != 0 && (shared.flags & 8) == 0 {
                finish_composing_shadow(shared);
                let (s, e) = (
                    shared.sel_start.min(shared.sel_end),
                    shared.sel_start.max(shared.sel_end),
                );
                replace_range_shadow(shared, s, e, "\n", 1, false);
            } else {
                finish_composing_shadow(shared);
            }
            Some(ImeCommand::Action {
                session: sid,
                action: code,
                seq,
                at,
            })
        }))
    });
    matches!(outcome.into_outcome(), jni::Outcome::Ok(true))
}

extern "system" fn native_reject_stale<'local>(
    mut env: EnvUnowned<'local>,
    _class: JClass<'local>,
) {
    let _ = env.with_env(|_env| -> jni::errors::Result<()> {
        state().lock().unwrap().stale_rejected += 1;
        Ok(())
    });
}

extern "system" fn native_dismiss_keyboard<'local>(
    mut env: EnvUnowned<'local>,
    _class: JClass<'local>,
    session: jlong,
) {
    let _ = env.with_env(|_env| -> jni::errors::Result<()> {
        let _ = enqueue_command(session, |_shared, sid, seq, at| {
            Some(ImeCommand::Dismiss {
                session: sid,
                seq,
                at,
            })
        });
        Ok(())
    });
}

pub fn enqueue_hardware_action(action: u32) -> bool {
    let sid = { state().lock().unwrap().active_session };
    if sid == 0 {
        return false;
    }
    enqueue_command(sid as jlong, |_shared, session, seq, at| {
        Some(ImeCommand::Action {
            session,
            action,
            seq,
            at,
        })
    })
}

extern "system" fn native_query_text<'local>(
    mut env: EnvUnowned<'local>,
    _class: JClass<'local>,
    session: jlong,
    kind: jint,
    arg1: jint,
    _arg2: jint,
) -> JString<'local> {
    let outcome = env.with_env(|env| -> jni::errors::Result<JString<'local>> {
        let result = {
            let shared = state().lock().unwrap();
            let sid = session.max(0) as u64;
            if sid == 0 || sid != shared.active_session {
                None
            } else {
                let lo = shared.sel_start.min(shared.sel_end);
                let hi = shared.sel_start.max(shared.sel_end);
                let (lo_b, _) = snap_cluster_byte(&shared.text, lo, false);
                let (hi_b, _) = snap_cluster_byte(&shared.text, hi, true);
                let hi_b = hi_b.max(lo_b);
                let slice = match kind {
                    0 => {
                        let n = arg1.max(0) as usize;
                        let (from, _) = snap_cluster_byte(&shared.text, lo.saturating_sub(n), true);
                        shared.text[from.min(lo_b)..lo_b].to_owned()
                    }
                    1 => {
                        let n = arg1.max(0) as usize;
                        let (to, _) = snap_cluster_byte(&shared.text, hi.saturating_add(n), false);
                        shared.text[hi_b..to.max(hi_b)].to_owned()
                    }
                    2 => shared.text[lo_b..hi_b].to_owned(),
                    _ => shared.text.clone(),
                };
                Some(slice)
            }
        };
        match result {
            Some(s) => env.new_string(s),
            None => Ok(JString::null()),
        }
    });
    match outcome.into_outcome() {
        jni::Outcome::Ok(s) => s,
        _ => JString::null(),
    }
}

extern "system" fn native_query_state<'local>(
    mut env: EnvUnowned<'local>,
    _class: JClass<'local>,
    session: jlong,
) -> JIntArray<'local> {
    let outcome = env.with_env(|env| -> jni::errors::Result<JIntArray<'local>> {
        let values = {
            let shared = state().lock().unwrap();
            let sid = session.max(0) as u64;
            if sid == 0 || sid != shared.active_session {
                [0, 0, 0, -1, -1, 0]
            } else {
                [
                    1,
                    shared.sel_start as jint,
                    shared.sel_end as jint,
                    shared.comp_start,
                    shared.comp_end,
                    utf16_len(&shared.text) as jint,
                ]
            }
        };
        let arr = env.new_int_array(values.len())?;
        arr.set_region(env, 0, &values)?;
        Ok(arr)
    });
    match outcome.into_outcome() {
        jni::Outcome::Ok(a) => a,
        _ => JIntArray::null(),
    }
}

extern "system" fn native_metrics<'local>(
    mut env: EnvUnowned<'local>,
    _class: JClass<'local>,
) -> JLongArray<'local> {
    let outcome = env.with_env(|env| -> jni::errors::Result<JLongArray<'local>> {
        let values = {
            let shared = state().lock().unwrap();
            [
                shared.active_session as jlong,
                shared.edit_seq as jlong,
                shared.presented_seq as jlong,
                shared.last_edit_us as jlong,
                shared.last_submit_us as jlong,
                shared.stale_rejected as jlong,
                shared.commits as jlong,
            ]
        };
        let arr = env.new_long_array(values.len())?;
        arr.set_region(env, 0, &values)?;
        Ok(arr)
    });
    match outcome.into_outcome() {
        jni::Outcome::Ok(a) => a,
        _ => JLongArray::null(),
    }
}

pub fn init(app: &AndroidApp) {
    let waker = app.create_waker();
    {
        let mut shared = state().lock().unwrap();
        shared.waker = Some(waker);
    }
    let Ok(vm) = JavaVM::singleton() else {
        log::error!("JavaVM singleton unavailable");
        return;
    };
    let raw_activity = app.activity_as_ptr();
    let res = vm.attach_current_thread(|env| -> jni::errors::Result<()> {
        let local = unsafe { JObject::from_raw(env, raw_activity.cast()) };
        let global = env.new_global_ref(&local)?;
        let class = env.get_object_class(&local)?;
        let methods = unsafe {
            [
                NativeMethod::from_raw_parts(
                    jni_str!("nativeBeginBatch"),
                    jni_str!("(J)Z"),
                    native_begin_batch as *mut c_void,
                ),
                NativeMethod::from_raw_parts(
                    jni_str!("nativeEndBatch"),
                    jni_str!("(J)Z"),
                    native_end_batch as *mut c_void,
                ),
                NativeMethod::from_raw_parts(
                    jni_str!("nativeSetComposingText"),
                    jni_str!("(JLjava/lang/String;I)Z"),
                    native_set_composing_text as *mut c_void,
                ),
                NativeMethod::from_raw_parts(
                    jni_str!("nativeCommitText"),
                    jni_str!("(JLjava/lang/String;I)Z"),
                    native_commit_text as *mut c_void,
                ),
                NativeMethod::from_raw_parts(
                    jni_str!("nativeSetComposingRegion"),
                    jni_str!("(JII)Z"),
                    native_set_composing_region as *mut c_void,
                ),
                NativeMethod::from_raw_parts(
                    jni_str!("nativeFinishComposingText"),
                    jni_str!("(J)Z"),
                    native_finish_composing_text as *mut c_void,
                ),
                NativeMethod::from_raw_parts(
                    jni_str!("nativeSetSelection"),
                    jni_str!("(JII)Z"),
                    native_set_selection as *mut c_void,
                ),
                NativeMethod::from_raw_parts(
                    jni_str!("nativeReplaceText"),
                    jni_str!("(JIILjava/lang/String;I)Z"),
                    native_replace_text as *mut c_void,
                ),
                NativeMethod::from_raw_parts(
                    jni_str!("nativeDeleteSurroundingText"),
                    jni_str!("(JIIZ)Z"),
                    native_delete_surrounding_text as *mut c_void,
                ),
                NativeMethod::from_raw_parts(
                    jni_str!("nativePerformAction"),
                    jni_str!("(JI)Z"),
                    native_perform_action as *mut c_void,
                ),
                NativeMethod::from_raw_parts(
                    jni_str!("nativeDismissKeyboard"),
                    jni_str!("(J)V"),
                    native_dismiss_keyboard as *mut c_void,
                ),
                NativeMethod::from_raw_parts(
                    jni_str!("nativeRejectStale"),
                    jni_str!("()V"),
                    native_reject_stale as *mut c_void,
                ),
                NativeMethod::from_raw_parts(
                    jni_str!("nativeQueryText"),
                    jni_str!("(JIII)Ljava/lang/String;"),
                    native_query_text as *mut c_void,
                ),
                NativeMethod::from_raw_parts(
                    jni_str!("nativeQueryState"),
                    jni_str!("(J)[I"),
                    native_query_state as *mut c_void,
                ),
                NativeMethod::from_raw_parts(
                    jni_str!("nativeMetrics"),
                    jni_str!("()[J"),
                    native_metrics as *mut c_void,
                ),
            ]
        };
        unsafe { env.register_native_methods(&class, &methods)? };
        state().lock().unwrap().activity = Some(Arc::new(global));
        Ok(())
    });
    if let Err(err) = res {
        log::error!("IME init failed: {err:?}");
    }
}

pub fn drain() -> Vec<ImeCommand> {
    let mut shared = state().lock().unwrap();
    shared.queue.drain(..).collect()
}

pub fn record_presented(seq: u64, edit_us: u64, submit_us: u64) {
    let mut shared = state().lock().unwrap();
    if seq > shared.presented_seq {
        shared.presented_seq = seq;
    }
    shared.last_edit_us = edit_us;
    shared.last_submit_us = submit_us;
}

pub fn notify_action(action: &str) {
    let activity = { state().lock().unwrap().activity.clone() };
    let (Ok(vm), Some(activity)) = (JavaVM::singleton(), activity) else {
        return;
    };
    let _ = vm.attach_current_thread(|env| -> jni::errors::Result<()> {
        let jtext = env.new_string(action)?;
        env.call_method(
            activity.as_ref().as_ref(),
            jni_str!("notifyLastAction"),
            jni_sig!("(Ljava/lang/String;)V"),
            &[JValue::Object(&jtext)],
        )?;
        Ok(())
    });
}

fn push_to_java(
    session: u64,
    flags: u32,
    text: &str,
    sel_start: i32,
    sel_end: i32,
    comp_start: i32,
    comp_end: i32,
    commits: u64,
    restart_input: bool,
) {
    let activity = { state().lock().unwrap().activity.clone() };
    let (Ok(vm), Some(activity)) = (JavaVM::singleton(), activity) else {
        return;
    };
    let res = vm.attach_current_thread(|env| -> jni::errors::Result<()> {
        let jtext = env.new_string(text)?;
        let args = [
            JValue::Long(session as jlong),
            JValue::Int(flags as jint),
            JValue::Object(&jtext),
            JValue::Int(sel_start),
            JValue::Int(sel_end),
            JValue::Int(comp_start),
            JValue::Int(comp_end),
            JValue::Long(commits as jlong),
            JValue::Bool(restart_input),
        ];
        env.call_method(
            activity.as_ref().as_ref(),
            jni_str!("syncImeSession"),
            jni_sig!("(JILjava/lang/String;IIIIJZ)V"),
            &args,
        )?;
        Ok(())
    });
    if let Err(err) = res {
        log::warn!("syncImeSession failed: {err:?}");
    }
}

#[ffi_export]
pub fn loom_android_ime_state(
    session: u64,
    flags: u32,
    limit: i32,
    text: char_p::Ref<'_>,
    sel_start: i32,
    sel_end: i32,
    comp_start: i32,
    comp_end: i32,
    commits: u64,
    ack_seq: u64,
    restart: bool,
) {
    let text_str = text.to_str();
    let should_push = {
        let mut shared = state().lock().unwrap();
        let session_changed = session != shared.active_session;
        if session_changed || (ack_seq >= shared.edit_seq && shared.batch_depth == 0) {
            if session_changed {
                shared.queue.clear();
                shared.batch_depth = 0;
            }
            shared.active_session = session;
            shared.flags = flags;
            shared.limit = limit.max(0) as usize;
            shared.text.clear();
            shared.text.push_str(text_str);
            shared.sel_start = sel_start.max(0) as usize;
            shared.sel_end = sel_end.max(0) as usize;
            shared.comp_start = comp_start;
            shared.comp_end = comp_end;
            shared.commits = commits;
            true
        } else {
            false
        }
    };
    if should_push {
        push_to_java(
            session,
            flags,
            text_str,
            sel_start,
            sel_end,
            comp_start,
            comp_end,
            commits,
            restart,
        );
    }
}
