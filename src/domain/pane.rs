//! ペインの識別子を表すドメインモデル。

use std::fmt;

/// ペインの安定した識別子。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct PaneId(pub u64);

impl fmt::Display for PaneId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "pane-{}", self.0)
    }
}

/// タブ（ペイン）の最大数。自動タイリングは最大3行・1行4タブを想定する。
pub const MAX_PANES: usize = 12;

/// 現在のインデックスから前後のタブのインデックスを求める。端では循環する。
///
/// 現在のインデックスが無いときは、前方向なら先頭、後ろ方向なら末尾を返す。
pub fn adjacent_index(current: Option<usize>, count: usize, forward: bool) -> Option<usize> {
    if count == 0 {
        return None;
    }
    match current {
        Some(index) if forward => Some((index + 1) % count),
        Some(index) => Some((index + count - 1) % count),
        None if forward => Some(0),
        None => Some(count - 1),
    }
}

/// Cmd+数字で選ばれるタブの種類。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TabPositionTarget {
    /// ピン留めタブ（0始まりの位置）。
    Pinned(usize),
    /// グループタブ（サブタブのタイル表示）。
    Group,
    /// サブタブ（0始まりの位置）。
    Subtab(usize),
}

/// Cmd+数字の位置（1始まり）を、ピン留め数とサブタブ数から対象へ変換する。
///
/// ピン留めが1つならグループは2番目、2つなら3番目になる。
/// グループの次からサブタブ順に割り当てる。
pub fn tab_position_target(
    position: usize,
    pinned_count: usize,
    subtab_count: usize,
) -> Option<TabPositionTarget> {
    if position == 0 {
        return None;
    }
    if position <= pinned_count {
        return Some(TabPositionTarget::Pinned(position - 1));
    }
    if position == pinned_count + 1 {
        return if subtab_count > 0 {
            Some(TabPositionTarget::Group)
        } else {
            None
        };
    }
    let subtab_index = position - pinned_count - 2;
    if subtab_index < subtab_count {
        Some(TabPositionTarget::Subtab(subtab_index))
    } else {
        None
    }
}

/// サブタブの並び順を移動して並び替える。
///
/// ドラッグしたタブを対象タブの前（`after` が false）または後ろへ移す。
/// 移動元の後ろにあるタブは詰まる。対象が無い場合やドラッグ元と対象が同じ場合、
/// 実質的な位置が変わらない場合は変更しない。変更したときだけ `true` を返す。
pub fn reorder_subtabs(
    subtabs: &mut Vec<PaneId>,
    dragged: PaneId,
    target: PaneId,
    after: bool,
) -> bool {
    if dragged == target {
        return false;
    }
    let Some(from) = subtabs.iter().position(|id| *id == dragged) else {
        return false;
    };
    if !subtabs.contains(&target) {
        return false;
    }
    let moved = subtabs.remove(from);
    let target_index = subtabs
        .iter()
        .position(|id| *id == target)
        .expect("対象タブの存在は確認済み");
    let insert_index = if after {
        target_index + 1
    } else {
        target_index
    };
    subtabs.insert(insert_index, moved);
    insert_index != from
}

#[cfg(test)]
mod tests {
    use super::{PaneId, TabPositionTarget, adjacent_index, reorder_subtabs, tab_position_target};

    #[test]
    fn adjacent_index_moves_forward_and_backward() {
        assert_eq!(adjacent_index(Some(0), 3, true), Some(1));
        assert_eq!(adjacent_index(Some(1), 3, true), Some(2));
        assert_eq!(adjacent_index(Some(1), 3, false), Some(0));
    }

    #[test]
    fn adjacent_index_wraps_around() {
        assert_eq!(adjacent_index(Some(2), 3, true), Some(0));
        assert_eq!(adjacent_index(Some(0), 3, false), Some(2));
        assert_eq!(adjacent_index(Some(0), 1, true), Some(0));
        assert_eq!(adjacent_index(Some(0), 1, false), Some(0));
    }

    #[test]
    fn adjacent_index_handles_missing_current_and_empty() {
        assert_eq!(adjacent_index(None, 3, true), Some(0));
        assert_eq!(adjacent_index(None, 3, false), Some(2));
        assert_eq!(adjacent_index(Some(0), 0, true), None);
        assert_eq!(adjacent_index(None, 0, false), None);
    }

    #[test]
    fn tab_position_maps_pinned_then_group_then_subtabs() {
        assert_eq!(
            tab_position_target(1, 1, 3),
            Some(TabPositionTarget::Pinned(0))
        );
        assert_eq!(tab_position_target(2, 1, 3), Some(TabPositionTarget::Group));
        assert_eq!(
            tab_position_target(3, 1, 3),
            Some(TabPositionTarget::Subtab(0))
        );
        assert_eq!(
            tab_position_target(2, 2, 1),
            Some(TabPositionTarget::Pinned(1))
        );
        assert_eq!(tab_position_target(3, 2, 1), Some(TabPositionTarget::Group));
        assert_eq!(tab_position_target(1, 0, 0), None);
        assert_eq!(tab_position_target(0, 2, 2), None);
        assert_eq!(tab_position_target(9, 1, 1), None);
    }

    #[test]
    fn reorder_subtabs_moves_to_target() {
        let mut order = vec![PaneId(1), PaneId(2), PaneId(3), PaneId(4)];
        assert!(reorder_subtabs(&mut order, PaneId(1), PaneId(3), true));
        assert_eq!(order, vec![PaneId(2), PaneId(3), PaneId(1), PaneId(4)]);
        assert!(reorder_subtabs(&mut order, PaneId(4), PaneId(2), false));
        assert_eq!(order, vec![PaneId(4), PaneId(2), PaneId(3), PaneId(1)]);
    }

    #[test]
    fn reorder_subtabs_keeps_order_when_effectively_unchanged() {
        let mut order = vec![PaneId(1), PaneId(2), PaneId(3)];
        assert!(!reorder_subtabs(&mut order, PaneId(2), PaneId(2), true));
        assert!(!reorder_subtabs(&mut order, PaneId(1), PaneId(2), false));
        assert!(!reorder_subtabs(&mut order, PaneId(2), PaneId(1), true));
        assert!(!reorder_subtabs(&mut order, PaneId(9), PaneId(1), true));
        assert!(!reorder_subtabs(&mut order, PaneId(1), PaneId(9), true));
        assert_eq!(order, vec![PaneId(1), PaneId(2), PaneId(3)]);
    }
}
