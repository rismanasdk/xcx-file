use std::path::Path;

/// Returns supported output formats for a recognized image, CSV, or JSON input.
pub fn supported_targets(input_path: String) -> Vec<String> {
    if let Some(targets) = crate::convert::archive::supported_targets(&input_path) {
        return targets;
    }

    match extension(&input_path).as_deref() {
        Some("csv") if crate::convert::data::is_readable_csv(&input_path) => vec!["json".into()],
        Some("json") if crate::convert::data::is_convertible_json(&input_path) => {
            vec!["csv".into()]
        }
        _ => crate::convert::image::supported_targets(&input_path),
    }
}

/// Converts an image, CSV, or JSON file to a supported format selected by the output extension.
pub fn convert(input_path: String, output_path: String) -> Result<(), String> {
    if let Some((input_kind, output_kind)) =
        crate::convert::archive::conversion_kinds(&input_path, &output_path)
    {
        return crate::convert::archive::convert(
            &input_path,
            &output_path,
            input_kind,
            output_kind,
        );
    }

    match (
        extension(&input_path).as_deref(),
        extension(&output_path).as_deref(),
    ) {
        (Some("csv"), Some("json")) => crate::convert::data::csv_to_json(&input_path, &output_path),
        (Some("json"), Some("csv")) => crate::convert::data::json_to_csv(&input_path, &output_path),
        (_, Some("png" | "jpg" | "jpeg" | "webp")) => {
            crate::convert::image::convert(&input_path, &output_path)
        }
        (_, Some(target)) => Err(format!("Unsupported output extension: .{target}")),
        (_, None) => Err(format!(
            "Output path '{output_path}' has no valid extension"
        )),
    }
}

fn extension(path: &str) -> Option<String> {
    Path::new(path)
        .extension()
        .and_then(|extension| extension.to_str())
        .map(str::to_ascii_lowercase)
}
