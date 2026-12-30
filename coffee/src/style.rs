//! The system's text, line and window colours, light and dark.

use coffee::{Color, Cx, rgb};

#[derive(Clone, Copy)]
pub struct Style {
    pub text: Color,
    pub secondary: Color,
    pub line: Color,
    pub window: Color,
    pub well: Color,
    pub accent: Color,
}

pub fn style(cx: &mut Cx) -> Style {
    let dark = cx.is_dark();
    let ink = if dark { Color::WHITE } else { Color::BLACK };
    Style {
        text: ink.alpha(0.85),
        secondary: ink.alpha(if dark { 0.55 } else { 0.5 }),
        line: ink.alpha(if dark { 0.12 } else { 0.1 }),
        window: if dark { rgb(0x282828) } else { rgb(0xececec) },
        well: ink.alpha(0.05),
        accent: cx.accent_color(),
    }
}
