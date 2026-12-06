//! タブ数に応じた固定グリッドのレイアウト計算。

/// タブ数から行数を求める。
///
/// - 1〜4タブ: 1行
/// - 5〜8タブ: 2行
/// - 9〜12タブ: 3行
///
/// 13タブ以上は4タブごとに1行を増やす。
pub fn row_count(count: usize) -> usize {
    count.div_ceil(4)
}

/// タブ数から列数を求める（ceil(タブ数 / 行数)）。
pub fn columns(count: usize) -> usize {
    if count == 0 {
        return 0;
    }
    count.div_ceil(row_count(count))
}

/// グリッド内の1タブの配置。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct GridCell {
    /// 左上から列順に数えたタブの並び順（0始まり）。
    pub tab_index: usize,
    /// 縦方向の占有行数。不足セルと統合した場合はその分を含む。
    pub row_span: usize,
}

/// タブ数から列ごとの配置を求める。
///
/// 固定グリッドを左上から縦方向に埋め（1列目を上から順に、次に2列目）、
/// 最終列に不足するセルは空白にせず、直上のタブを縦に伸ばして統合する。
/// 例: 6タブは3列2行で、左から1・2、3・4、5・6と並ぶ。
/// 5タブでは右端列はタブ5（5番目、index 4）が上下に長く表示される。
pub fn layout(count: usize) -> Vec<Vec<GridCell>> {
    if count == 0 {
        return Vec::new();
    }
    let rows = row_count(count);
    let cols = columns(count);
    let mut result = Vec::with_capacity(cols);
    for col in 0..cols {
        let mut column = Vec::new();
        for row in 0..rows {
            let tab_index = col * rows + row;
            if tab_index >= count {
                continue;
            }
            let row_span = if row + 1 < rows && col * rows + row + 1 >= count {
                rows - row
            } else {
                1
            };
            column.push(GridCell {
                tab_index,
                row_span,
            });
        }
        result.push(column);
    }
    result
}

#[cfg(test)]
mod tests {
    use super::{GridCell, columns, layout, row_count};

    fn cell(tab_index: usize, row_span: usize) -> GridCell {
        GridCell {
            tab_index,
            row_span,
        }
    }

    #[test]
    fn row_count_follows_row_bands() {
        assert_eq!(row_count(1), 1);
        assert_eq!(row_count(4), 1);
        assert_eq!(row_count(5), 2);
        assert_eq!(row_count(8), 2);
        assert_eq!(row_count(9), 3);
        assert_eq!(row_count(12), 3);
    }

    #[test]
    fn columns_follow_fixed_grid() {
        assert_eq!(columns(1), 1);
        assert_eq!(columns(4), 4);
        assert_eq!(columns(5), 3);
        assert_eq!(columns(7), 4);
        assert_eq!(columns(9), 3);
        assert_eq!(columns(12), 4);
    }

    #[test]
    fn layout_merges_missing_cells_in_last_column_upward() {
        // 5タブ: 右端列はタブ5（index 4）が縦に長く表示される
        assert_eq!(
            layout(5),
            vec![
                vec![cell(0, 1), cell(1, 1)],
                vec![cell(2, 1), cell(3, 1)],
                vec![cell(4, 2)],
            ]
        );
        // 7タブ: 右端列はタブ7（index 6）が縦に長く表示される
        assert_eq!(
            layout(7),
            vec![
                vec![cell(0, 1), cell(1, 1)],
                vec![cell(2, 1), cell(3, 1)],
                vec![cell(4, 1), cell(5, 1)],
                vec![cell(6, 2)],
            ]
        );
        // 10タブ: 右端列はタブ10（index 9）が3行分縦に長く表示される
        assert_eq!(
            layout(10),
            vec![
                vec![cell(0, 1), cell(1, 1), cell(2, 1)],
                vec![cell(3, 1), cell(4, 1), cell(5, 1)],
                vec![cell(6, 1), cell(7, 1), cell(8, 1)],
                vec![cell(9, 3)],
            ]
        );
    }

    #[test]
    fn layout_full_grid_has_no_merges() {
        // 6タブは左から1・2、3・4、5・6と縦方向に埋める
        assert_eq!(
            layout(6),
            vec![
                vec![cell(0, 1), cell(1, 1)],
                vec![cell(2, 1), cell(3, 1)],
                vec![cell(4, 1), cell(5, 1)],
            ]
        );
        assert_eq!(
            layout(9),
            vec![
                vec![cell(0, 1), cell(1, 1), cell(2, 1)],
                vec![cell(3, 1), cell(4, 1), cell(5, 1)],
                vec![cell(6, 1), cell(7, 1), cell(8, 1)],
            ]
        );
        assert_eq!(layout(1), vec![vec![cell(0, 1)]]);
        assert!(layout(0).is_empty());
    }

    #[test]
    fn layout_covers_every_tab_once() {
        for count in 1..=12 {
            let columns = layout(count);
            let mut seen: Vec<usize> = columns
                .iter()
                .flat_map(|column| column.iter().map(|cell| cell.tab_index))
                .collect();
            seen.sort_unstable();
            assert_eq!(seen, (0..count).collect::<Vec<_>>(), "{count} tabs");
            for column in &columns {
                let spans: usize = column.iter().map(|cell| cell.row_span).sum();
                assert_eq!(spans, row_count(count), "{count} tabs column height");
            }
        }
    }
}
