use std::path::Path;

use image::{DynamicImage, ImageFormat, ImageReader};

const SUPPORTED_TARGETS: [&str; 3] = ["png", "jpg", "webp"];

pub fn supported_targets(input_path: &str) -> Vec<String> {
    if load_supported_image(input_path).is_err() {
        return Vec::new();
    }

    SUPPORTED_TARGETS
        .iter()
        .map(|target| (*target).to_owned())
        .collect()
}

pub fn convert(input_path: &str, output_path: &str) -> Result<(), String> {
    let output_format = output_format(output_path)?;
    let image = load_supported_image(input_path)?;

    let result = if output_format == ImageFormat::Jpeg {
        // JPEG has no alpha channel, so convert transparencies to an RGB image before encoding.
        DynamicImage::ImageRgb8(image.to_rgb8()).save_with_format(output_path, output_format)
    } else {
        image.save_with_format(output_path, output_format)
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

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};

    use super::*;

    static NEXT_ID: AtomicUsize = AtomicUsize::new(0);

    fn temp_path(extension: &str) -> std::path::PathBuf {
        let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
        std::env::temp_dir().join(format!("xcx-image-{}-{id}.{extension}", std::process::id()))
    }

    #[test]
    fn converts_png_to_jpeg_and_backed_file_is_decodable() {
        let input = temp_path("png");
        let output = temp_path("jpg");
        let source = DynamicImage::new_rgba8(2, 2);
        source.save_with_format(&input, ImageFormat::Png).unwrap();

        convert(input.to_str().unwrap(), output.to_str().unwrap()).unwrap();

        let converted = ImageReader::open(&output).unwrap().decode().unwrap();
        assert_eq!((converted.width(), converted.height()), (2, 2));
        assert_eq!(converted.color(), image::ColorType::Rgb8);
        let _ = std::fs::remove_file(input);
        let _ = std::fs::remove_file(output);
    }

    #[test]
    fn lists_supported_image_targets_for_decodable_image() {
        let input = temp_path("png");
        DynamicImage::new_rgb8(1, 1)
            .save_with_format(&input, ImageFormat::Png)
            .unwrap();

        assert_eq!(
            supported_targets(input.to_str().unwrap()),
            vec!["png", "jpg", "webp"]
        );
        let _ = std::fs::remove_file(input);
    }
}
