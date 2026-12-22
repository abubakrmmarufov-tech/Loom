#![deny(warnings)]

mod surface;
#[cfg(test)]
mod tests;
mod traces;

use gpui::{
    App, AppContext, AsyncApp, Bounds, Pixels, QuitMode, Size, TitlebarOptions, Window,
    WindowBounds, WindowHandle, WindowOptions, px, size,
};
use std::{cell::Cell, process::ExitCode, rc::Rc, time::Duration};
use surface::{Surface, live};
use traces::Traces;

const OPENED: Size<Pixels> = size(px(480.), px(320.));
const RESIZED: Size<Pixels> = size(px(640.), px(480.));
const STEP: Duration = Duration::from_millis(50);
const STEPS: usize = 200;
const IDLE: Duration = Duration::from_secs(1);

type Outcome<T = ()> = Result<T, String>;

fn main() -> ExitCode {
    let smoke = std::env::args().any(|argument| argument == "--smoke");
    let passed = Rc::new(Cell::new(!smoke));
    let result = passed.clone();
    let quit = if smoke {
        QuitMode::Explicit
    } else {
        QuitMode::LastWindowClosed
    };
    gpui_platform::application()
        .with_quit_mode(quit)
        .run(move |cx: &mut App| {
            cx.spawn(async move |cx| {
                if !smoke {
                    if let Err(error) = open(cx, OPENED).await {
                        println!("{error}");
                        cx.update(|cx| cx.quit());
                    }
                    return;
                }
                match run_lifecycle(cx).await {
                    Ok(()) => result.set(true),
                    Err(error) => println!("smoke failed: {error}"),
                }
                cx.update(|cx| cx.quit());
            })
            .detach();
        });
    if passed.get() {
        ExitCode::SUCCESS
    } else {
        ExitCode::FAILURE
    }
}

async fn run_lifecycle(cx: &mut AsyncApp) -> Outcome {
    let mut traces = Traces::default();
    expect(traces.missing() == 4, "traces before the run")?;

    let window = open(cx, OPENED).await?;
    traces.record("open");
    stay_idle(cx, window, "open").await?;

    resize(cx, window).await?;
    traces.record("resize");
    let before = resources(cx, window)?;

    update(cx, window, |_, window| window.minimize_window())?;
    wait(cx, "minimize", |cx| {
        read(cx, window, |_, window| !window.is_visible())
    })
    .await?;
    println!("minimize");
    stay_idle(cx, window, "minimized").await?;

    let hidden = update(cx, window, |surface, _| surface.draws())?;
    update(cx, window, |_, window| window.activate_window())?;
    wait(cx, "restore", |cx| {
        read(cx, window, |surface, window| {
            window.is_visible() && window.viewport_size() == RESIZED && surface.draws() > hidden
        })
    })
    .await?;
    println!("restore");
    stay_idle(cx, window, "restored").await?;

    close(cx, window).await?;
    traces.record("close");

    let window = open(cx, RESIZED).await?;
    traces.record("reopen");
    resize(cx, window).await?;
    stay_idle(cx, window, "reopened").await?;
    let after = resources(cx, window)?;
    println!("windows and surfaces: {before:?} before, {after:?} after reopen");
    expect(
        before == (1, 1) && after == before,
        "resource counts after reopen",
    )?;

    close(cx, window).await?;
    traces.record("close");
    expect(traces.missing() == 0, "traces after the run")
}

async fn open(cx: &mut AsyncApp, size: Size<Pixels>) -> Outcome<WindowHandle<Surface>> {
    let opening = cx.update(|cx| {
        let options = WindowOptions {
            window_bounds: Some(WindowBounds::Windowed(Bounds::centered(None, size, cx))),
            titlebar: Some(TitlebarOptions {
                title: Some("GPUI Windows surface".into()),
                ..Default::default()
            }),
            ..Default::default()
        };
        cx.open_window(options, |_, cx| cx.new(|_| Surface::new()))
    });
    let window = opening.await.map_err(|error| format!("open: {error:#}"))?;
    wait(cx, "first frame", |cx| {
        read(cx, window, |surface, window| {
            window.is_visible() && surface.draws() > 0
        })
    })
    .await?;
    Ok(window)
}

async fn resize(cx: &mut AsyncApp, window: WindowHandle<Surface>) -> Outcome {
    update(cx, window, |_, window| window.resize(RESIZED))?;
    wait(cx, "resize", |cx| {
        read(cx, window, |_, window| window.viewport_size() == RESIZED)
    })
    .await
}

async fn close(cx: &mut AsyncApp, window: WindowHandle<Surface>) -> Outcome {
    update(cx, window, |_, window| window.remove_window())?;
    wait(cx, "close", |cx| {
        cx.update(|cx| cx.windows().is_empty()) && live() == 0
    })
    .await?;
    println!("live surfaces after close: {}", live());
    Ok(())
}

async fn stay_idle(cx: &mut AsyncApp, window: WindowHandle<Surface>, state: &str) -> Outcome {
    cx.background_executor().timer(IDLE).await;
    let before = update(cx, window, |surface, _| surface.draws())?;
    cx.background_executor().timer(IDLE).await;
    let redraws = update(cx, window, |surface, _| surface.draws())? - before;
    println!("redraws while {state} and idle: {redraws}");
    expect(redraws == 0, "redraw while idle")
}

async fn wait(cx: &mut AsyncApp, what: &str, ready: impl Fn(&mut AsyncApp) -> bool) -> Outcome {
    for _ in 0..STEPS {
        if ready(cx) {
            return Ok(());
        }
        cx.background_executor().timer(STEP).await;
    }
    Err(format!("{what} did not finish"))
}

fn resources(cx: &mut AsyncApp, window: WindowHandle<Surface>) -> Outcome<(usize, usize)> {
    update(cx, window, |_, _| ())?;
    Ok((cx.update(|cx| cx.windows().len()), live()))
}

fn read(
    cx: &mut AsyncApp,
    window: WindowHandle<Surface>,
    check: impl FnOnce(&Surface, &Window) -> bool,
) -> bool {
    update(cx, window, |surface, window| check(surface, window)).unwrap_or(false)
}

fn update<T>(
    cx: &mut AsyncApp,
    window: WindowHandle<Surface>,
    run: impl FnOnce(&mut Surface, &mut Window) -> T,
) -> Outcome<T> {
    cx.update(|cx| window.update(cx, |surface, window, _| run(surface, window)))
        .map_err(|error| format!("window: {error:#}"))
}

fn expect(holds: bool, what: &str) -> Outcome {
    if holds {
        Ok(())
    } else {
        Err(format!("unexpected {what}"))
    }
}
