//! Styled inline text and the line breaker that lays it out.
//!
//! Inline content is modelled as a flat list of [`Run`]s — a slice of text
//! plus the emphasis flags in force over it — rather than a tree.  Wrapping
//! then works on runs directly, which is what makes `**bo**ld` break as one
//! word: the word boundary search never looks at the style, only at the
//! characters.

use crate::classes;
use crate::protocol::Prop;
use unicode_width::UnicodeWidthChar;
use unicode_width::UnicodeWidthStr;

/// Emphasis state in force over a run.  Several can be active at once, and
/// each contributes its own text property — Vim happily overlaps them.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Style {
    pub bold: bool,
    pub italic: bool,
    pub strike: bool,
    pub code: bool,
    pub link: bool,
    pub image: bool,
    /// A class applied on top of the flags, used for heading text and for the
    /// dim URL suffix after a link.
    pub base: Option<&'static str>,
}

impl Style {
    /// The classes this style contributes, most general first so that the
    /// later, more specific ones win on equal property priority.
    fn classes(&self) -> impl Iterator<Item = &'static str> {
        [
            self.base,
            match (self.bold, self.italic) {
                (true, true) => Some(classes::BOLD_ITALIC),
                (true, false) => Some(classes::BOLD),
                (false, true) => Some(classes::ITALIC),
                (false, false) => None,
            },
            self.strike.then_some(classes::STRIKE),
            if self.image {
                Some(classes::IMAGE)
            } else {
                self.link.then_some(classes::LINK)
            },
            self.code.then_some(classes::CODE),
        ]
        .into_iter()
        .flatten()
    }
}

/// A styled slice of inline text.
#[derive(Debug, Clone)]
pub struct Run {
    pub text: String,
    pub style: Style,
    /// 1-based source line this text came from, 0 when unknown.  Carried all
    /// the way through wrapping so a wrapped paragraph still scroll-syncs to
    /// the right source line rather than to the paragraph's first line.
    pub src: u32,
    /// Link target, when the run is part of a link's text.  Recorded per run
    /// so the Vim side can offer "follow the link under the cursor".
    pub href: Option<String>,
}

impl Run {
    pub fn new(text: impl Into<String>, style: Style, src: u32) -> Self {
        Self {
            text: text.into(),
            style,
            src,
            href: None,
        }
    }
}

/// One laid-out row: text plus properties with 1-based byte columns, relative
/// to the start of the row (the caller shifts them past any block prefix).
#[derive(Debug, Default)]
pub struct Laid {
    pub text: String,
    pub props: Vec<Prop>,
    pub src: u32,
    /// Link spans on this row, as `(byte_col, byte_len, href)`.
    pub links: Vec<(usize, usize, String)>,
}

/// The sentinel a hard break (`Event::HardBreak`, i.e. two trailing spaces)
/// is encoded as in the run stream.
pub const HARD_BREAK: char = '\u{0}';

/// A variation selector can change the preceding glyph's width. Account
/// for it before a wrap or a clip decides whether that glyph fits.
pub fn glyph_width(text: &str, offset: usize, ch: char) -> usize {
    let end = offset + ch.len_utf8();
    if let Some(selector @ '\u{fe00}'..='\u{fe0f}') = text[end..].chars().next() {
        return text[offset..end + selector.len_utf8()].width();
    }
    ch.width().unwrap_or(0)
}

/// Lay out `runs` into rows no wider than `avail` display columns.
///
/// `avail` of 0 means "do not wrap": everything lands on one row, hard breaks
/// excepted. Rows are returned with no trailing whitespace.
pub fn wrap(runs: &[Run], avail: usize) -> Vec<Laid> {
    let mut layout = Layout {
        avail,
        ..Default::default()
    };
    // Only the current word needs lookahead, even when a paragraph fills
    // thousands of rows. Borrow its pieces across style seams and reuse the
    // allocation. CJK text can have a break opportunity after every glyph.
    let mut word = Vec::new();
    for run in runs {
        let mut start = 0;
        for (offset, ch) in run.text.char_indices() {
            let end = offset + ch.len_utf8();
            if ch == HARD_BREAK || ch.is_whitespace() {
                if start < offset {
                    word.push((run, &run.text[start..offset]));
                }
                layout.word(&word);
                word.clear();
                start = end;
                if ch == HARD_BREAK {
                    layout.new_row();
                } else if !layout.row.text.is_empty() {
                    // The space belongs to this run. Taking its style from
                    // the next word would colour the gap before a link and
                    // leave spaces inside a link without a click target.
                    layout.space = Some(run);
                }
            } else if ch.width().unwrap_or(0) >= 2 {
                word.push((run, &run.text[start..end]));
                layout.word(&word);
                word.clear();
                start = end;
            }
        }
        if start < run.text.len() {
            word.push((run, &run.text[start..]));
        }
    }
    layout.word(&word);
    if !layout.row.text.is_empty() || layout.rows.is_empty() {
        layout.new_row();
    }
    layout.rows
}

#[derive(Default)]
struct Layout<'a> {
    avail: usize,
    rows: Vec<Laid>,
    row: Laid,
    width: usize,
    space: Option<&'a Run>,
    span: Option<(&'a Run, usize)>,
}

impl<'a> Layout<'a> {
    fn new_row(&mut self) {
        self.finish_span();
        self.rows.push(std::mem::take(&mut self.row));
        self.width = 0;
        self.space = None;
    }

    fn word(&mut self, pieces: &[(&'a Run, &str)]) {
        if pieces.is_empty() {
            return;
        }
        let width: usize = pieces.iter().map(|(_, text)| text.width()).sum();
        if self.avail > 0
            && !self.row.text.is_empty()
            && self.width + usize::from(self.space.is_some()) + width > self.avail
        {
            self.new_row();
        }
        if let Some(run) = self.space.take() {
            self.append(run, " ");
            self.width += 1;
        }

        if self.avail == 0 || width <= self.avail {
            for &(run, text) in pieces {
                self.append(run, text);
            }
            self.width += width;
            return;
        }

        // Even an empty row can't fit this word. Split by display width,
        // carrying the width across style changes and keeping UTF-8 intact.
        for &(run, text) in pieces {
            let mut start = 0;
            for (offset, ch) in text.char_indices() {
                let cw = glyph_width(text, offset, ch);
                if self.width > 0 && self.width + cw > self.avail {
                    if start < offset {
                        self.append(run, &text[start..offset]);
                    }
                    self.new_row();
                    start = offset;
                }
                self.width += cw;
            }
            self.append(run, &text[start..]);
        }
        // Ligatures can take fewer columns than their individual parts.
        self.width = self.row.text.width();
    }

    // Emit properties once per source run on a row. A long CJK link with
    // emphasis would otherwise emit two properties per glyph and compare the
    // entire destination at every break opportunity.
    fn append(&mut self, run: &'a Run, text: &str) {
        if !self.span.is_some_and(|(prev, _)| std::ptr::eq(prev, run)) {
            self.finish_span();
            self.span = Some((run, self.row.text.len()));
        }
        self.row.text.push_str(text);
    }

    fn finish_span(&mut self) {
        let Some((run, start)) = self.span.take() else {
            return;
        };
        if self.row.src == 0 && run.src > 0 {
            self.row.src = run.src;
        }
        let col = start + 1;
        let len = self.row.text.len() - start;
        for class in run.style.classes() {
            push_prop(&mut self.row.props, Prop(col, len, class));
        }
        if let Some(href) = &run.href {
            match self.row.links.last_mut() {
                Some(last) if last.0 + last.1 == col && last.2 == *href => last.1 += len,
                _ => self.row.links.push((col, len, href.clone())),
            }
        }
    }
}

fn push_prop(props: &mut Vec<Prop>, prop: Prop) {
    if let Some(last) = props.last_mut()
        && last.2 == prop.2
        && last.0 + last.1 == prop.0
    {
        last.1 += prop.1;
        return;
    }
    props.push(prop);
}

/// Drop or shorten properties that would run past `len` bytes.  `prop_add()`
/// errors on a column past the end of the line, so this is not cosmetic.
pub fn clamp(props: &mut Vec<Prop>, len: usize) {
    props.retain_mut(|prop| {
        if prop.0 > len {
            return false;
        }
        prop.1 = prop.1.min(len + 1 - prop.0);
        prop.1 > 0
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    fn plain(text: &str) -> Vec<Run> {
        vec![Run::new(text, Style::default(), 1)]
    }

    #[test]
    fn wraps_on_word_boundaries() {
        let rows = wrap(&plain("the quick brown fox jumps"), 10);
        assert_eq!(
            rows.iter().map(|r| r.text.as_str()).collect::<Vec<_>>(),
            vec!["the quick", "brown fox", "jumps"]
        );
    }

    #[test]
    fn zero_avail_means_no_wrapping() {
        let rows = wrap(&plain("the quick brown fox jumps"), 0);
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].text, "the quick brown fox jumps");
    }

    #[test]
    fn over_wide_word_is_split_not_dropped() {
        let rows = wrap(&plain("https://example.com/a/very/long/path"), 12);
        let joined: String = rows.iter().map(|r| r.text.as_str()).collect();
        assert_eq!(joined, "https://example.com/a/very/long/path");
        assert!(rows.iter().all(|r| r.text.width() <= 12));
    }

    #[test]
    fn cjk_breaks_between_glyphs_and_respects_double_width() {
        let rows = wrap(&plain("中文换行测试内容"), 6);
        assert!(rows.len() > 1);
        assert!(rows.iter().all(|r| r.text.width() <= 6));
        let joined: String = rows.iter().map(|r| r.text.as_str()).collect();
        assert_eq!(joined, "中文换行测试内容");
    }

    #[test]
    fn a_split_word_keeps_emoji_presentation_width_on_its_last_row() {
        let rows = wrap(&plain("aaaaaaaaaaaaa❤️ z"), 8);
        assert_eq!(rows.len(), 3);
        assert_eq!(rows[1].text, "aaaaa❤️");
        assert_eq!(rows[2].text, "z");
    }

    #[test]
    fn a_long_styled_link_costs_one_span_per_row_per_class() {
        let text = "编辑文档".repeat(1000);
        let mut run = Run::new(
            &text,
            Style {
                bold: true,
                link: true,
                ..Default::default()
            },
            9,
        );
        run.href = Some("docs.md".into());
        let rows = wrap(&[run], 80);
        assert_eq!(rows.len(), 100);
        for row in rows {
            assert_eq!(row.text, &text[..120]);
            assert_eq!(row.src, 9);
            assert_eq!(row.links, [(1, 120, "docs.md".into())]);
            assert_eq!(
                row.props,
                [Prop(1, 120, classes::BOLD), Prop(1, 120, classes::LINK)]
            );
        }
    }

    #[test]
    fn wrapping_discards_only_spaces_at_row_boundaries() {
        let style = Style {
            code: true,
            ..Default::default()
        };
        let runs = [
            Run::new("before ", Style::default(), 3),
            Run::new(format!("a   b  cd  {HARD_BREAK}  ef "), style, 3),
        ];
        let rows = wrap(&runs, 10);
        assert_eq!(rows.len(), 3);
        assert_eq!(rows[0].text, "before a b");
        assert_eq!(rows[0].props, [Prop(8, 3, classes::CODE)]);
        assert_eq!(rows[1].text, "cd");
        assert_eq!(rows[2].text, "ef");
    }

    #[test]
    fn style_spans_survive_a_break_mid_phrase() {
        let runs = vec![
            Run::new(
                "bo",
                Style {
                    bold: true,
                    ..Default::default()
                },
                1,
            ),
            Run::new("ld", Style::default(), 1),
            Run::new(" tail", Style::default(), 1),
        ];
        let rows = wrap(&runs, 40);
        assert_eq!(rows[0].text, "bold tail");
        assert_eq!(rows[0].props, vec![Prop(1, 2, classes::BOLD)]);
    }

    #[test]
    fn a_styled_word_is_never_broken_at_a_style_seam() {
        let runs = vec![
            Run::new(
                "aaa",
                Style {
                    bold: true,
                    ..Default::default()
                },
                1,
            ),
            Run::new("bbb", Style::default(), 1),
        ];
        // "aaabbb" is 6 wide and does not fit in 4, but it is one word, so it
        // must be split by width rather than at the seam.
        let rows = wrap(&runs, 4);
        assert_eq!(rows[0].text, "aaab");
    }

    #[test]
    fn properties_never_escape_their_row() {
        let runs = vec![Run::new(
            "word ",
            Style {
                bold: true,
                ..Default::default()
            },
            1,
        )];
        let rows = wrap(&runs, 40);
        assert_eq!(rows[0].text, "word");
        for prop in &rows[0].props {
            assert!(prop.0 + prop.1 - 1 <= rows[0].text.len());
        }
    }

    #[test]
    fn hard_break_starts_a_new_row() {
        let runs = vec![Run::new(format!("one{HARD_BREAK}two"), Style::default(), 1)];
        let rows = wrap(&runs, 40);
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0].text, "one");
        assert_eq!(rows[1].text, "two");
    }

    #[test]
    fn source_line_follows_the_text_not_the_block() {
        let runs = vec![
            Run::new("first", Style::default(), 7),
            Run::new(" ", Style::default(), 0),
            Run::new("second", Style::default(), 8),
        ];
        let rows = wrap(&runs, 6);
        assert_eq!(rows[0].src, 7);
        assert_eq!(rows[1].src, 8);
    }

    #[test]
    fn link_spans_merge_across_style_runs() {
        let mut a = Run::new(
            "bold",
            Style {
                bold: true,
                link: true,
                ..Default::default()
            },
            1,
        );
        a.href = Some("http://x".into());
        let mut b = Run::new(
            "text",
            Style {
                link: true,
                ..Default::default()
            },
            1,
        );
        b.href = Some("http://x".into());
        let rows = wrap(&[a, b], 40);
        assert_eq!(rows[0].links, vec![(1, 8, "http://x".to_string())]);
    }
}
