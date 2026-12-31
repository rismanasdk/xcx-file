use std::path::Path;

use image::{DynamicImage, ImageFormat, ImageReader};

const SUPPORTED_TARGETS: [&str; 3] = ["png", "jpg", "webp"];

/// Returns the output formats available for a readable PNG, JPG, or WebP input.
pub fn supported_targets(input_path: String) -> Vec<String> {
    match load_supported_image(&input_path) {
        Ok(_) => SUPPORTED_TARGETS
            .iter()
            .map(|target| (*target).to_owned())
            .collect(),
        Err(_) => Vec::new(),
    }
}

/// Converts a PNG, JPG, or WebP image to the format selected by `output_path`'s extension.
pub fn convert(input_path: String, output_path: String) -> Result<(), String> {
    let output_format = output_format(&output_path)?;
    let image = load_supported_image(&input_path)?;

    let result = if output_format == ImageFormat::Jpeg {
        // JPEG has no alpha channel, so convert transparencies to an RGB image before encoding.
        DynamicImage::ImageRgb8(image.to_rgb8()).save_with_format(&output_path, output_format)
    } else {
        image.save_with_format(&output_path, output_format)
    };

    result.map_err(|error| format!("Failed to save image to '{output_path}': {error}"))
}

fn load_supported_image(input_path: &str) -> Result<DynamicImage, String> {
    let reader = ImageReader::open(input_path)
        .map_err(|error| format!("Failed to open image '{input_path}': {error}"))?
        .with_guessed_format()
        .map_err(|error| format!("Failed to detect image format for '{input_path}': {error}"))?;

    match reader.format() {
        Some(ImageFormat::Png | ImageFormat::Jpeg | ImageFormat::WebP) => {}
        Some(format) => {
            return Err(format!(
                "Unsupported input format for '{input_path}': {format:?}"
            ));
        }
        None => return Err(format!("Could not detect image format for '{input_path}'")),
    }

    reader
        .decode()
        .map_err(|error| format!("Failed to decode image '{input_path}': {error}"))
}

fn output_format(output_path: &str) -> Result<ImageFormat, String> {
    let extension = Path::new(output_path)
        .extension()
        .and_then(|extension| extension.to_str())
        .ok_or_else(|| format!("Output path '{output_path}' has no valid extension"))?
        .to_ascii_lowercase();

    match extension.as_str() {
        "png" => Ok(ImageFormat::Png),
        "jpg" | "jpeg" => Ok(ImageFormat::Jpeg),
        "webp" => Ok(ImageFormat::WebP),
        _ => Err(format!("Unsupported output extension: .{extension}")),
    }
}
