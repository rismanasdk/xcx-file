use std::{collections::BTreeSet, path::Path};

use calamine::{open_workbook_auto, Data, Reader};
use serde_json::{Map, Value};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Conversion {
    XlsxToCsv,
    XlsxToJson,
    CsvToXlsx,
    JsonToXlsx,
}

pub fn conversion_kind(input_path: &str, output_path: &str) -> Option<Conversion> {
    match (
        extension(input_path).as_deref(),
        extension(output_path).as_deref(),
    ) {
        (Some("xlsx"), Some("csv")) => Some(Conversion::XlsxToCsv),
        (Some("xlsx"), Some("json")) => Some(Conversion::XlsxToJson),
        (Some("csv"), Some("xlsx")) => Some(Conversion::CsvToXlsx),
        (Some("json"), Some("xlsx")) => Some(Conversion::JsonToXlsx),
        _ => None,
    }
}

pub fn is_readable_xlsx(input_path: &str) -> bool {
    first_sheet(input_path).is_ok()
}

pub fn convert(input_path: &str, output_path: &str, conversion: Conversion) -> Result<(), String> {
    match conversion {
        Conversion::XlsxToCsv => xlsx_to_csv(input_path, output_path),
        Conversion::XlsxToJson => xlsx_to_json(input_path, output_path),
        Conversion::CsvToXlsx => csv_to_xlsx(input_path, output_path),
        Conversion::JsonToXlsx => json_to_xlsx(input_path, output_path),
    }
}

fn xlsx_to_csv(input_path: &str, output_path: &str) -> Result<(), String> {
    let range = first_sheet(input_path)?;
    let mut writer = csv::Writer::from_path(output_path)
        .map_err(|error| format!("Failed to create CSV '{output_path}': {error}"))?;

    for row in range.rows() {
        writer
            .write_record(row.iter().map(cell_text))
            .map_err(|error| format!("Failed to write CSV '{output_path}': {error}"))?;
    }
    writer
        .flush()
        .map_err(|error| format!("Failed to finish CSV '{output_path}': {error}"))
}

fn xlsx_to_json(input_path: &str, output_path: &str) -> Result<(), String> {
    let range = first_sheet(input_path)?;
    let mut rows = range.rows();
    let Some(header_row) = rows.next() else {
        return write_json(output_path, &Value::Array(Vec::new()));
    };
    let headers = header_row.iter().map(cell_text).collect::<Vec<_>>();
    let objects = rows
        .map(|row| {
            Value::Object(
                headers
                    .iter()
                    .zip(row.iter())
                    .map(|(header, cell)| (header.clone(), Value::String(cell_text(cell))))
                    .collect::<Map<String, Value>>(),
            )
        })
        .collect::<Vec<_>>();
    write_json(output_path, &Value::Array(objects))
}

fn csv_to_xlsx(input_path: &str, output_path: &str) -> Result<(), String> {
    let mut reader = csv::Reader::from_path(input_path)
        .map_err(|error| format!("Failed to read CSV '{input_path}': {error}"))?;
    let headers = reader
        .headers()
        .map_err(|error| format!("Failed to read CSV header in '{input_path}': {error}"))?
        .clone();
    let mut workbook = rust_xlsxwriter::Workbook::new();
    let worksheet = workbook.add_worksheet();

    for (column, header) in headers.iter().enumerate() {
        worksheet
            .write_string(0, column as u16, header)
            .map_err(|error| format!("Failed writing XLSX header: {error}"))?;
    }
    for (row_index, record) in reader.records().enumerate() {
        let record = record
            .map_err(|error| format!("Failed to read CSV record in '{input_path}': {error}"))?;
        for (column, value) in record.iter().enumerate() {
            worksheet
                .write_string((row_index + 1) as u32, column as u16, value)
                .map_err(|error| format!("Failed writing XLSX cell: {error}"))?;
        }
    }
    workbook
        .save(output_path)
        .map_err(|error| format!("Failed to write XLSX '{output_path}': {error}"))
}

fn json_to_xlsx(input_path: &str, output_path: &str) -> Result<(), String> {
    let rows = read_json_rows(input_path)?;
    let headers = rows
        .iter()
        .flat_map(|object| object.keys().cloned())
        .collect::<BTreeSet<_>>()
        .into_iter()
        .collect::<Vec<_>>();
    let mut workbook = rust_xlsxwriter::Workbook::new();
    let worksheet = workbook.add_worksheet();

    for (column, header) in headers.iter().enumerate() {
        worksheet
            .write_string(0, column as u16, header)
            .map_err(|error| format!("Failed writing XLSX header: {error}"))?;
    }
    for (row_index, row) in rows.iter().enumerate() {
        for (column, header) in headers.iter().enumerate() {
            let value = match row.get(header) {
                None | Some(Value::Null) => String::new(),
                Some(Value::String(value)) => value.clone(),
                Some(value) => value.to_string(),
            };
            worksheet
                .write_string((row_index + 1) as u32, column as u16, value)
                .map_err(|error| format!("Failed writing XLSX cell: {error}"))?;
        }
    }
    workbook
        .save(output_path)
        .map_err(|error| format!("Failed to write XLSX '{output_path}': {error}"))
}

fn first_sheet(input_path: &str) -> Result<calamine::Range<Data>, String> {
    let mut workbook = open_workbook_auto(input_path)
        .map_err(|error| format!("Failed to open XLSX '{input_path}': {error}"))?;
    let sheet_name = workbook
        .sheet_names()
        .first()
        .cloned()
        .ok_or_else(|| format!("XLSX '{input_path}' contains no worksheets"))?;
    workbook.worksheet_range(&sheet_name).map_err(|error| {
        format!("Failed to read first worksheet '{sheet_name}' from '{input_path}': {error}")
    })
}

fn cell_text(cell: &Data) -> String {
    match cell {
        Data::Empty => String::new(),
        Data::String(value) => value.clone(),
        _ => cell.to_string(),
    }
}

fn read_json_rows(input_path: &str) -> Result<Vec<Map<String, Value>>, String> {
    let file = std::fs::File::open(input_path)
        .map_err(|error| format!("Failed to open JSON '{input_path}': {error}"))?;
    let value: Value = serde_json::from_reader(file)
        .map_err(|error| format!("Failed to parse JSON '{input_path}': {error}"))?;
    let rows = value.as_array().ok_or_else(|| {
        format!("Invalid JSON for XLSX conversion in '{input_path}': expected a top-level array of objects")
    })?;
    rows.iter()
        .enumerate()
        .map(|(index, row)| {
            row.as_object().cloned().ok_or_else(|| {
                format!("Invalid JSON for XLSX conversion in '{input_path}': element at index {index} is not an object")
            })
        })
        .collect()
}

fn write_json(output_path: &str, value: &Value) -> Result<(), String> {
    if Path::new(output_path).is_dir() {
        return Err(format!("Output path '{output_path}' is a directory"));
    }
    let contents = serde_json::to_vec_pretty(value)
        .map_err(|error| format!("Failed to serialize JSON for '{output_path}': {error}"))?;
    std::fs::write(output_path, contents)
        .map_err(|error| format!("Failed to write JSON '{output_path}': {error}"))
}

fn extension(path: &str) -> Option<String> {
    Path::new(path)
        .extension()
        .and_then(|extension| extension.to_str())
        .map(str::to_ascii_lowercase)
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};

    use super::*;

    static NEXT_ID: AtomicUsize = AtomicUsize::new(0);

    fn temp_path(extension: &str) -> std::path::PathBuf {
        let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
        std::env::temp_dir().join(format!("xcx-sheet-{}-{id}.{extension}", std::process::id()))
    }

    fn make_workbook(path: &Path) {
        let mut workbook = rust_xlsxwriter::Workbook::new();
        let first = workbook.add_worksheet();
        first.write_string(0, 0, "code").unwrap();
        first.write_string(0, 1, "description").unwrap();
        first.write_string(1, 0, "00123").unwrap();
        first.write_string(1, 1, "first sheet").unwrap();
        let second = workbook.add_worksheet();
        second.write_string(0, 0, "ignored").unwrap();
        second.write_string(1, 0, "second sheet").unwrap();
        workbook.save(path).unwrap();
    }

    #[test]
    fn xlsx_to_csv_reads_first_sheet_and_preserves_leading_zero_text() {
        let input = temp_path("xlsx");
        let output = temp_path("csv");
        make_workbook(&input);

        xlsx_to_csv(input.to_str().unwrap(), output.to_str().unwrap()).unwrap();

        let mut reader = csv::Reader::from_path(&output).unwrap();
        let record = reader.records().next().unwrap().unwrap();
        assert_eq!(&record[0], "00123");
        assert_eq!(&record[1], "first sheet");
        let _ = std::fs::remove_file(input);
        let _ = std::fs::remove_file(output);
    }

    #[test]
    fn xlsx_to_json_keeps_text_cells_as_strings() {
        let input = temp_path("xlsx");
        let output = temp_path("json");
        make_workbook(&input);

        xlsx_to_json(input.to_str().unwrap(), output.to_str().unwrap()).unwrap();

        let result: Value = serde_json::from_reader(std::fs::File::open(&output).unwrap()).unwrap();
        assert_eq!(result[0]["code"], "00123");
        assert_eq!(result.as_array().unwrap().len(), 1);
        let _ = std::fs::remove_file(input);
        let _ = std::fs::remove_file(output);
    }

    #[test]
    fn csv_to_xlsx_stores_values_as_text() {
        let input = temp_path("csv");
        let output = temp_path("xlsx");
        std::fs::write(&input, "code,label\n00123,leading zeros\n").unwrap();

        csv_to_xlsx(input.to_str().unwrap(), output.to_str().unwrap()).unwrap();

        let mut workbook: calamine::Xlsx<_> = calamine::open_workbook(&output).unwrap();
        let range = workbook.worksheet_range_at(0).unwrap().unwrap();
        assert_eq!(range.get_value((1, 0)), Some(&Data::String("00123".into())));
        let _ = std::fs::remove_file(input);
        let _ = std::fs::remove_file(output);
    }

    #[test]
    fn json_to_xlsx_keeps_string_values_verbatim() {
        let input = temp_path("json");
        let output = temp_path("xlsx");
        std::fs::write(&input, r#"[{"code":"00123","value":7}]"#).unwrap();

        json_to_xlsx(input.to_str().unwrap(), output.to_str().unwrap()).unwrap();

        let mut workbook: calamine::Xlsx<_> = calamine::open_workbook(&output).unwrap();
        let range = workbook.worksheet_range_at(0).unwrap().unwrap();
        let string_values = range.rows().nth(1).unwrap();
        assert!(string_values
            .iter()
            .any(|cell| cell == &Data::String("00123".into())));
        let _ = std::fs::remove_file(input);
        let _ = std::fs::remove_file(output);
    }
}
