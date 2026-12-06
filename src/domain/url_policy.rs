//! ユーザー入力URLの正規化とナビゲーション可否のポリシー。

use url::Url;

/// ユーザーが入力した文字列を https URL へ正規化する。
///
/// スキームが無い場合は https を補い、http は https へ引き上げる。
pub fn normalize_user_url(input: &str) -> Result<String, String> {
    let trimmed = input.trim();
    if trimmed.is_empty() {
        return Err("URLを入力してください".to_string());
    }
    if trimmed.chars().any(char::is_whitespace) {
        return Err("URLに空白は含められません".to_string());
    }
    let candidate = if has_scheme(trimmed) {
        trimmed.to_string()
    } else {
        format!("https://{trimmed}")
    };
    let mut url = Url::parse(&candidate).map_err(|_| "URLを読み取れませんでした".to_string())?;
    if url.scheme() == "http" {
        url.set_scheme("https")
            .map_err(|_| "URLを読み取れませんでした".to_string())?;
    }
    if url.scheme() != "https" || url.host_str().is_none() {
        return Err("https のURLのみ開けます".to_string());
    }
    Ok(url.to_string())
}

/// ページのオリジン直下にある既定のファビコンURLを求める。
pub fn favicon_url_for(page_url: &str) -> Option<String> {
    Url::parse(page_url).ok().and_then(|url| {
        url.origin()
            .ascii_serialization()
            .parse::<Url>()
            .ok()
            .map(|mut origin| {
                origin.set_path("/favicon.ico");
                origin.to_string()
            })
    })
}

/// アプリ内ナビゲーションを許可するURLかどうか。
///
/// https のみ許可する。内部遷移用の about:blank は許可する。
pub fn is_allowed_navigation(url: &str) -> bool {
    if url == "about:blank" {
        return true;
    }
    Url::parse(url)
        .map(|parsed| parsed.scheme() == "https" && parsed.host_str().is_some())
        .unwrap_or(false)
}

fn has_scheme(value: &str) -> bool {
    match value.split_once("://") {
        Some((scheme, _)) => {
            !scheme.is_empty()
                && scheme
                    .chars()
                    .all(|c| c.is_ascii_alphanumeric() || matches!(c, '+' | '-' | '.'))
        }
        None => false,
    }
}

#[cfg(test)]
mod tests {
    use super::{favicon_url_for, is_allowed_navigation, normalize_user_url};

    #[test]
    fn normalize_adds_https_to_bare_host() {
        assert_eq!(
            normalize_user_url("www.youtube.com/watch?v=abc").unwrap(),
            "https://www.youtube.com/watch?v=abc"
        );
    }

    #[test]
    fn normalize_upgrades_http() {
        assert_eq!(
            normalize_user_url("http://example.com/live").unwrap(),
            "https://example.com/live"
        );
    }

    #[test]
    fn normalize_rejects_empty_and_non_https() {
        assert!(normalize_user_url("  ").is_err());
        assert!(normalize_user_url("file:///etc/hosts").is_err());
    }

    #[test]
    fn favicon_url_uses_origin_root() {
        assert_eq!(
            favicon_url_for("https://www.youtube.com/watch?v=abc").as_deref(),
            Some("https://www.youtube.com/favicon.ico")
        );
        assert_eq!(favicon_url_for("not a url"), None);
    }

    #[test]
    fn navigation_allows_only_https_and_about_blank() {
        assert!(is_allowed_navigation("https://www.youtube.com/"));
        assert!(is_allowed_navigation("about:blank"));
        assert!(!is_allowed_navigation("http://example.com/"));
        assert!(!is_allowed_navigation("file:///etc/hosts"));
        assert!(!is_allowed_navigation("not a url"));
    }
}
