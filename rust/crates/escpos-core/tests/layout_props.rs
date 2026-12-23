//! Property tests verifying layout invariants (never overflow paper width).

use escpos_core::escpos::command::Align;
use escpos_core::layout::{
    TableColumn, display_width, format_row_lines, format_table_row, pad_cell,
    resolve_column_widths, wrap_text,
};
use proptest::prelude::*;

proptest! {
    #[test]
    fn wrap_text_never_exceeds_max_width(
        input in "[a-zA-Z0-9 \n]{0,120}",
        max_width in 2usize..=80usize
    ) {
        let lines = wrap_text(&input, max_width);
        prop_assert!(!lines.is_empty());
        for line in lines {
            prop_assert!(
                display_width(&line) <= max_width,
                "line {:?} exceeded max_width {}",
                line,
                max_width
            );
        }
    }

    #[test]
    fn pad_cell_matches_exact_width_for_ascii(
        input in "[a-zA-Z0-9 ]{0,40}",
        width in 1usize..=48usize,
        align_idx in 0u8..=2u8
    ) {
        let align = match align_idx {
            0 => Align::Left,
            1 => Align::Center,
            _ => Align::Right,
        };
        let padded = pad_cell(&input, width, align);
        prop_assert_eq!(display_width(&padded), width);
    }

    #[test]
    fn format_row_lines_never_overflows_total_width(
        left in "[a-zA-Z0-9 ]{0,60}",
        right in "[a-zA-Z0-9., ]{0,30}",
        total_width in 8usize..=64usize,
        gap in 1usize..=3usize
    ) {
        let lines = format_row_lines(&left, &right, total_width, gap);
        prop_assert!(!lines.is_empty());
        for line in lines {
            prop_assert!(
                display_width(&line) <= total_width,
                "row line {:?} exceeded total_width {}",
                line,
                total_width
            );
        }
    }

    #[test]
    fn auto_table_rows_never_overflow_paper_width(
        col_count in 1usize..=5usize,
        total_width in 16usize..=64usize,
        cell_a in "[a-zA-Z0-9 ]{0,30}",
        cell_b in "[a-zA-Z0-9 ]{0,30}"
    ) {
        let columns: Vec<TableColumn> = (0..col_count).map(|_| TableColumn::auto()).collect();
        let widths = resolve_column_widths(&columns, total_width, 1).unwrap();
        let aligns = vec![Align::Left; col_count];
        let cells: Vec<String> = (0..col_count)
            .map(|i| if i % 2 == 0 { cell_a.clone() } else { cell_b.clone() })
            .collect();

        let lines = format_table_row(&cells, &widths, &aligns, 1);
        for line in lines {
            prop_assert!(
                display_width(&line) <= total_width,
                "table line {:?} exceeded total_width {}",
                line,
                total_width
            );
        }
    }
}
