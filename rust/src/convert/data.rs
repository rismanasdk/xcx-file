use std::{collections::BTreeSet, fs::File, path::Path};

use serde_json::{Map, Value};

pub fn is_readable_csv(input_path: &str) -> bool {
    csv::Reader::from_path(input_path).is_ok()
}

pub fn is_convertible_json(input_path: &str) -> bool {
    read_json_rows(input_path).is_ok()
}

pub fn csv_to_json(input_path: &str, output_path: &str) -> Result<(), String> {
    let mut reader = csv::Reader::from_path(input_path)
        .map_err(|error| format!("Failed to read CSV '{input_path}': {error}"))?;
    let headers = reader
        .headers()
        .map_err(|error| format!("Failed to read CSV header in '{input_path}': {error}"))?
        .clone();
    let mut rows = Vec::new();

    for record in reader.records() {
        let record = record
            .map_err(|error| format!("Failed to read CSV record in '{input_path}': {error}"))?;
        let object = headers
            .iter()
            .zip(record.iter())
            .map(|(header, value)| (header.to_owned(), Value::String(value.to_owned())))
            .collect::<Map<String, Value>>();
        rows.push(Value::Object(object));
    }

    write_json(output_path, &Value::Array(rows))
}

pub fn json_to_csv(input_path: &str, output_path: &str) -> Result<(), String> {
    let rows = read_json_rows(input_path)?;
    let headers = rows
        .iter()
        .flat_map(|object| object.keys().cloned())
        .collect::<BTreeSet<_>>()
        .into_iter()
        .collect::<Vec<_>>();
    let file = File::create(output_path)
        .map_err(|error| format!("Failed to create CSV '{output_path}': {error}"))?;
    let mut writer = csv::Writer::from_writer(file);
    writer
        .write_record(&headers)
        .map_err(|error| format!("Failed to write CSV header to '{output_path}': {error}"))?;

    for row in rows {
        let values = headers
            .iter()
            .map(|header| match row.get(header) {
                None | Some(Value::Null) => Ok(String::new()),
                Some(Value::String(value)) => Ok(value.clone()),
                Some(value @ (Value::Array(_) | Value::Object(_))) => {
                    serde_json::to_string(value).map_err(|error| error.to_string())
                }
                Some(value) => Ok(value.to_string()),
            })
            .collect::<Result<Vec<_>, _>>()
            .map_err(|error| format!("Failed to serialize JSON value to CSV: {error}"))?;
        writer
            .write_record(values)
            .map_err(|error| format!("Failed to write CSV record to '{output_path}': {error}"))?;
    }

    writer
        .flush()
        .map_err(|error| format!("Failed to finish CSV '{output_path}': {error}"))
}

fn read_json_rows(input_path: &str) -> Result<Vec<Map<String, Value>>, String> {
    let file = File::open(input_path)
        .map_err(|error| format!("Failed to open JSON '{input_path}': {error}"))?;
    let value: Value = serde_json::from_reader(file)
        .map_err(|error| format!("Failed to parse JSON '{input_path}': {error}"))?;
    let rows = value.as_array().ok_or_else(|| {
        format!(
            "Invalid JSON for CSV conversion in '{input_path}': expected a top-level array of objects"
        )
    })?;

    rows.iter()
        .enumerate()
        .map(|(index, row)| {
            row.as_object().cloned().ok_or_else(|| {
                format!(
                    "Invalid JSON for CSV conversion in '{input_path}': element at index {index} is not an object; expected an array of objects"
                )
            })
        })
        .collect()
}

fn write_json(output_path: &str, value: &Value) -> Result<(), String> {
    if Path::new(output_path).exists() && Path::new(output_path).is_dir() {
        return Err(format!("Output path '{output_path}' is a directory"));
    }
    let contents = serde_json::to_vec_pretty(value)
        .map_err(|error| format!("Failed to serialize JSON for '{output_path}': {error}"))?;
    std::fs::write(output_path, contents)
        .map_err(|error| format!("Failed to write JSON '{output_path}': {error}"))
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};

    use super::*;

    static NEXT_ID: AtomicUsize = AtomicUsize::new(0);

    fn temp_path(extension: &str) -> std::path::PathBuf {
        let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
        std::env::temp_dir().join(format!("xcx-data-{}-{id}.{extension}", std::process::id()))
    }

    #[test]
    fn csv_header_becomes_json_object_keys() {
        let input = temp_path("csv");
        let output = temp_path("json");
        std::fs::write(&input, "name,age\nAda,36\nLinus,55\n").unwrap();

        csv_to_json(input.to_str().unwrap(), output.to_str().unwrap()).unwrap();

        let result: Value = serde_json::from_reader(File::open(&output).unwrap()).unwrap();
        assert_eq!(result[0]["name"], "Ada");
        assert_eq!(result[0]["age"], "36");
        assert_eq!(result.as_array().unwrap().len(), 2);
        let _ = std::fs::remove_file(input);
        let _ = std::fs::remove_file(output);
    }

    #[test]
    fn json_objects_become_csv_records_with_union_of_headers() {
        let input = temp_path("json");
        let output = temp_path("csv");
        std::fs::write(
            &input,
            r#"[{"name":"Ada","active":true},{"name":"Linus","note":"hi, there"}]"#,
        )
        .unwrap();

        json_to_csv(input.to_str().unwrap(), output.to_str().unwrap()).unwrap();

        let mut reader = csv::Reader::from_path(&output).unwrap();
        assert_eq!(reader.headers().unwrap().len(), 3);
        let records = reader.records().collect::<Result<Vec<_>, _>>().unwrap();
        assert_eq!(records.len(), 2);
        assert!(records
            .iter()
            .any(|record| record.iter().any(|value| value == "hi, there")));
        let _ = std::fs::remove_file(input);
        let _ = std::fs::remove_file(output);
    }

    #[test]
    fn rejects_json_that_is_not_an_array_of_objects_with_clear_error() {
        let input = temp_path("json");
        let output = temp_path("csv");
        std::fs::write(&input, r#"{"name":"Ada"}"#).unwrap();

        let error = json_to_csv(input.to_str().unwrap(), output.to_str().unwrap()).unwrap_err();
        assert!(error.contains("expected a top-level array of objects"));
        let _ = std::fs::remove_file(input);
    }

    #[test]
    fn rejects_non_object_entries_in_json_array() {
        let input = temp_path("json");
        let output = temp_path("csv");
        std::fs::write(&input, r#"[{"name":"Ada"},42]"#).unwrap();

        let error = json_to_csv(input.to_str().unwrap(), output.to_str().unwrap()).unwrap_err();
        assert!(error.contains("element at index 1 is not an object"));
        let _ = std::fs::remove_file(input);
    }
}
