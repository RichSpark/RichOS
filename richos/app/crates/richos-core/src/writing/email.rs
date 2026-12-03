//! Join a spoken separator only when the speaker identifies an address.
//! Preserve the mailbox and domain exactly. A similar contact name can
//! belong to a different recipient.

fn addresses(text: &str) -> impl Iterator<Item = (usize, &str)> {
    text.match_indices(" at ").filter_map(move |(at, _)| {
        let before = &text[..at];
        let (intro, mailbox) = before.rsplit_once(char::is_whitespace)?;
        // An ordinary word here can be prose, e.g. "my email is listed at ...".
        if !mailbox.contains(['.', '_', '+']) {
            return None;
        }
        let cue = intro.trim_end();
        let explicit = [
            "address is",
            "address:",
            "email is",
            "e-mail is",
            "email:",
            "e-mail:",
            "email me at",
            "email us at",
        ]
        .iter()
        .any(|phrase| {
            cue.strip_suffix(phrase)
                .is_some_and(|prefix| prefix.is_empty() || prefix.ends_with(char::is_whitespace))
        });
        if !explicit {
            return None;
        }
        let valid_mailbox = mailbox.split('.').all(|part| {
            !part.is_empty()
                && part
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"_+-".contains(&b))
        });
        let mut rest = text[at + 4..].split_whitespace();
        let domain = rest
            .next()?
            .trim_end_matches(['.', ',', ';', ':', '!', '?']);
        let (_, suffix) = domain.rsplit_once('.')?;
        if !valid_mailbox
            || rest.next() == Some("dot")
            || suffix.len() < 2
            || !suffix.bytes().all(|b| b.is_ascii_alphabetic())
            || !domain.split('.').all(|part| {
                !part.is_empty()
                    && !part.starts_with('-')
                    && !part.ends_with('-')
                    && part.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
            })
        {
            return None;
        }
        Some((at, &text[at - mailbox.len()..at + 4 + domain.len()]))
    })
}

pub(super) fn format(original: &str, mut edited: String) -> String {
    if !edited.contains(['.', '_', '+']) {
        return edited;
    }
    let lower = edited.to_ascii_lowercase();
    if !lower.contains(" at ") {
        return edited;
    }
    let spoken = original.to_ascii_lowercase();
    if spoken.contains('`')
        || edited.contains('`')
        || [
            "literal",
            "verbatim",
            "obfuscat",
            "spell out",
            "write out",
            "as words",
            "word at",
            "at sign",
            "at symbol",
        ]
        .iter()
        .any(|cue| spoken.contains(cue))
    {
        return edited;
    }
    let heard: std::collections::BTreeSet<_> = addresses(&spoken).map(|(_, addr)| addr).collect();
    if heard.is_empty() {
        return edited;
    }
    let positions: Vec<_> = addresses(&lower)
        .filter_map(|(at, addr)| heard.contains(addr).then_some(at))
        .collect();
    for at in positions.into_iter().rev() {
        edited.replace_range(at..at + 4, "@");
    }
    edited
}

#[cfg(test)]
mod tests {
    use super::format;

    #[test]
    fn joins_only_the_separator_in_each_confirmed_address() {
        let raw = "The address is Jo.Lee+news at example.co.uk, and my email is team_ops at our-site.org.";
        let edited =
            "The address is Jo.Lee+news at example.co.uk.\nMy email is team_ops at our-site.org.";
        let expected =
            "The address is Jo.Lee+news@example.co.uk.\nMy email is team_ops@our-site.org.";
        assert_eq!(format(raw, edited.into()), expected);
        assert_eq!(format(raw, expected.into()), expected);
    }

    #[test]
    fn preserves_prose_literals_and_uncertain_recipients() {
        for text in [
            "Look for the team at example.org.",
            "Please email me at example.org.",
            "My email is listed at example.org.",
            "My email is jo.lee at example.co dot uk.",
            "My email is a..b at example.org.",
            "My email is jo.lee at example.org/path.",
            "Write this literally. My email is jo.lee at example.org.",
            "`my email is jo.lee at example.org`",
            "My email is Jo@example.org.",
        ] {
            assert_eq!(format(text, text.into()), text);
        }
        let edited = "My email is jon.lee at example.org.";
        assert_eq!(
            format("My email is john.lee at example.org.", edited.into()),
            edited
        );
    }
}
