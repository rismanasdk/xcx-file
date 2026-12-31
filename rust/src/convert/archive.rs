use std::{fs::File, io, path::Path};

use flate2::{read::GzDecoder, write::GzEncoder, Compression};
use tar::{Archive as TarArchive, Builder as TarBuilder, Header};
use zip::{write::FileOptions, CompressionMethod, ZipArchive, ZipWriter};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ArchiveKind {
    Zip,
    TarGz,
}

pub fn supported_targets(input_path: &str) -> Option<Vec<String>> {
    match archive_kind(input_path) {
        Some(ArchiveKind::Zip) => Some(vec!["tar.gz".into(), "tgz".into()]),
        Some(ArchiveKind::TarGz) => Some(vec!["zip".into()]),
        None => None,
    }
}

pub fn conversion_kinds(input_path: &str, output_path: &str) -> Option<(ArchiveKind, ArchiveKind)> {
    match (archive_kind(input_path), archive_kind(output_path)) {
        (Some(input), Some(output)) if input != output => Some((input, output)),
        _ => None,
    }
}

pub fn convert(
    input_path: &str,
    output_path: &str,
    input_kind: ArchiveKind,
    output_kind: ArchiveKind,
) -> Result<(), String> {
    match (input_kind, output_kind) {
        (ArchiveKind::Zip, ArchiveKind::TarGz) => zip_to_tar_gz(input_path, output_path),
        (ArchiveKind::TarGz, ArchiveKind::Zip) => tar_gz_to_zip(input_path, output_path),
        _ => Err("Archive conversion requires ZIP and TAR.GZ formats to differ".into()),
    }
}

fn archive_kind(path: &str) -> Option<ArchiveKind> {
    let path = path.to_ascii_lowercase();
    if path.ends_with(".tar.gz") || path.ends_with(".tgz") {
        Some(ArchiveKind::TarGz)
    } else if path.ends_with(".zip") {
        Some(ArchiveKind::Zip)
    } else {
        None
    }
}

fn zip_to_tar_gz(input_path: &str, output_path: &str) -> Result<(), String> {
    let input = File::open(input_path)
        .map_err(|error| format!("Failed to open ZIP archive '{input_path}': {error}"))?;
    let mut zip = ZipArchive::new(input).map_err(|error| zip_error(input_path, "open", error))?;
    let output = File::create(output_path)
        .map_err(|error| format!("Failed to create TAR.GZ archive '{output_path}': {error}"))?;
    let encoder = GzEncoder::new(output, Compression::default());
    let mut tar = TarBuilder::new(encoder);

    for index in 0..zip.len() {
        let mut entry = zip
            .by_index(index)
            .map_err(|error| zip_error(input_path, "read entry", error))?;
        let name = entry.name().to_owned();
        validate_entry_path(&name, input_path)?;
        let mut header = Header::new_gnu();
        if entry.is_dir() {
            header.set_entry_type(tar::EntryType::Directory);
            header.set_size(0);
            header.set_mode(0o755);
            header.set_cksum();
            tar.append_data(&mut header, name, io::empty())
                .map_err(|error| damaged_archive(input_path, "ZIP", error))?;
        } else {
            header.set_entry_type(tar::EntryType::Regular);
            header.set_size(entry.size());
            header.set_mode(0o644);
            header.set_cksum();
            tar.append_data(&mut header, name, &mut entry)
                .map_err(|error| damaged_archive(input_path, "ZIP", error))?;
        }
    }

    tar.into_inner()
        .map_err(|error| format!("Failed to finish TAR.GZ archive '{output_path}': {error}"))?
        .finish()
        .map_err(|error| format!("Failed to finish TAR.GZ archive '{output_path}': {error}"))?;
    Ok(())
}

fn tar_gz_to_zip(input_path: &str, output_path: &str) -> Result<(), String> {
    let input = File::open(input_path)
        .map_err(|error| format!("Failed to open TAR.GZ archive '{input_path}': {error}"))?;
    let decoder = GzDecoder::new(input);
    let mut tar = TarArchive::new(decoder);
    let output = File::create(output_path)
        .map_err(|error| format!("Failed to create ZIP archive '{output_path}': {error}"))?;
    let mut zip = ZipWriter::new(output);
    let options = || FileOptions::default().compression_method(CompressionMethod::Deflated);

    let entries = tar
        .entries()
        .map_err(|error| damaged_archive(input_path, "TAR.GZ", error))?;
    for entry in entries {
        let mut entry = entry.map_err(|error| damaged_archive(input_path, "TAR.GZ", error))?;
        let path = entry
            .path()
            .map_err(|error| damaged_archive(input_path, "TAR.GZ", error))?;
        let name = path
            .to_str()
            .ok_or_else(|| {
                format!("TAR.GZ archive '{input_path}' contains a non-UTF-8 entry path")
            })?
            .to_owned();
        validate_entry_path(&name, input_path)?;

        if entry.header().entry_type().is_dir() {
            let directory_name = if name.ends_with('/') {
                name
            } else {
                format!("{name}/")
            };
            zip.add_directory(directory_name, options())
                .map_err(|error| {
                    format!("Failed to write ZIP entry in '{output_path}': {error}")
                })?;
        } else if entry.header().entry_type().is_file() {
            zip.start_file(name, options()).map_err(|error| {
                format!("Failed to write ZIP entry in '{output_path}': {error}")
            })?;
            io::copy(&mut entry, &mut zip)
                .map_err(|error| damaged_archive(input_path, "TAR.GZ", error))?;
        } else {
            return Err(format!(
                "TAR.GZ archive '{input_path}' contains unsupported non-file entry '{name}'"
            ));
        }
    }

    zip.finish()
        .map_err(|error| format!("Failed to finish ZIP archive '{output_path}': {error}"))?;
    Ok(())
}

fn validate_entry_path(name: &str, archive_path: &str) -> Result<(), String> {
    let path = Path::new(name);
    let windows_absolute = name.starts_with(['/', '\\']) || name.as_bytes().get(1) == Some(&b':');
    let traversal = name.split(['/', '\\']).any(|component| component == "..");
    if path.is_absolute() || windows_absolute || traversal {
        return Err(format!(
            "Unsafe archive entry path '{name}' in '{archive_path}': absolute paths and '..' components are not allowed"
        ));
    }
    Ok(())
}

fn zip_error(path: &str, action: &str, error: zip::result::ZipError) -> String {
    let detail = error.to_string();
    let lower = detail.to_ascii_lowercase();
    if lower.contains("password") || lower.contains("encrypt") {
        format!("Cannot {action} ZIP archive '{path}': entry is password-protected; encrypted archives are not supported")
    } else {
        format!("Cannot {action} ZIP archive '{path}': archive is damaged or invalid: {detail}")
    }
}

fn damaged_archive(path: &str, format: &str, error: impl std::fmt::Display) -> String {
    format!("Cannot read {format} archive '{path}': archive is damaged or invalid: {error}")
}

#[cfg(test)]
mod tests {
    use std::{
        io::{Read, Write},
        sync::atomic::{AtomicUsize, Ordering},
    };

    use super::*;

    static NEXT_ID: AtomicUsize = AtomicUsize::new(0);

    fn temp_path(extension: &str) -> std::path::PathBuf {
        let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
        std::env::temp_dir().join(format!(
            "xcx-archive-{}-{id}.{extension}",
            std::process::id()
        ))
    }

    fn make_zip(path: &Path, name: &str, content: &[u8]) {
        let mut zip = ZipWriter::new(File::create(path).unwrap());
        zip.start_file(name, FileOptions::default()).unwrap();
        zip.write_all(content).unwrap();
        zip.finish().unwrap();
    }

    fn make_tar_gz(path: &Path, name: &str, content: &[u8]) {
        let encoder = GzEncoder::new(File::create(path).unwrap(), Compression::default());
        let mut tar = TarBuilder::new(encoder);
        let mut header = Header::new_gnu();
        header.as_mut_bytes()[..name.len()].copy_from_slice(name.as_bytes());
        header.set_size(content.len() as u64);
        header.set_mode(0o644);
        header.set_cksum();
        tar.append(&header, content).unwrap();
        tar.into_inner().unwrap().finish().unwrap();
    }

    #[test]
    fn recognizes_zip_and_compound_tar_gz_suffixes_case_insensitively() {
        assert_eq!(archive_kind("input.ZIP"), Some(ArchiveKind::Zip));
        assert_eq!(archive_kind("input.tar.gz"), Some(ArchiveKind::TarGz));
        assert_eq!(archive_kind("input.TGZ"), Some(ArchiveKind::TarGz));
        assert_eq!(archive_kind("input.gz"), None);
        assert_eq!(
            conversion_kinds("input.zip", "output.tar.gz"),
            Some((ArchiveKind::Zip, ArchiveKind::TarGz))
        );
    }

    #[test]
    fn converts_zip_to_targz_and_back_without_changing_file_content() {
        let zip_path = temp_path("zip");
        let tar_path = temp_path("tar.gz");
        let converted_zip_path = temp_path("zip");
        make_zip(&zip_path, "folder/data.txt", b"streamed payload");

        convert(
            zip_path.to_str().unwrap(),
            tar_path.to_str().unwrap(),
            ArchiveKind::Zip,
            ArchiveKind::TarGz,
        )
        .unwrap();
        convert(
            tar_path.to_str().unwrap(),
            converted_zip_path.to_str().unwrap(),
            ArchiveKind::TarGz,
            ArchiveKind::Zip,
        )
        .unwrap();

        let mut result = ZipArchive::new(File::open(&converted_zip_path).unwrap()).unwrap();
        let mut file = result.by_name("folder/data.txt").unwrap();
        let mut content = Vec::new();
        file.read_to_end(&mut content).unwrap();
        assert_eq!(content, b"streamed payload");
        let _ = std::fs::remove_file(zip_path);
        let _ = std::fs::remove_file(tar_path);
        let _ = std::fs::remove_file(converted_zip_path);
    }

    #[test]
    fn rejects_zip_entry_with_parent_traversal() {
        let zip_path = temp_path("zip");
        let tar_path = temp_path("tar.gz");
        make_zip(&zip_path, "../outside.txt", b"unsafe");

        let error =
            zip_to_tar_gz(zip_path.to_str().unwrap(), tar_path.to_str().unwrap()).unwrap_err();
        assert!(error.contains("Unsafe archive entry path"));
        let _ = std::fs::remove_file(zip_path);
        let _ = std::fs::remove_file(tar_path);
    }

    #[test]
    fn rejects_tar_entry_with_absolute_path() {
        let tar_path = temp_path("tgz");
        let zip_path = temp_path("zip");
        make_tar_gz(&tar_path, "/outside.txt", b"unsafe");

        let error =
            tar_gz_to_zip(tar_path.to_str().unwrap(), zip_path.to_str().unwrap()).unwrap_err();
        assert!(error.contains("Unsafe archive entry path"));
        let _ = std::fs::remove_file(tar_path);
        let _ = std::fs::remove_file(zip_path);
    }

    #[test]
    fn reports_corrupt_zip_clearly() {
        let zip_path = temp_path("zip");
        let tar_path = temp_path("tgz");
        std::fs::write(&zip_path, b"not a zip archive").unwrap();

        let error =
            zip_to_tar_gz(zip_path.to_str().unwrap(), tar_path.to_str().unwrap()).unwrap_err();
        assert!(error.contains("ZIP archive"));
        assert!(error.contains("damaged or invalid"));
        let _ = std::fs::remove_file(zip_path);
        let _ = std::fs::remove_file(tar_path);
    }

    #[test]
    fn reports_corrupt_tar_gz_clearly() {
        let tar_path = temp_path("tar.gz");
        let zip_path = temp_path("zip");
        std::fs::write(&tar_path, b"not a gzip archive").unwrap();

        let error =
            tar_gz_to_zip(tar_path.to_str().unwrap(), zip_path.to_str().unwrap()).unwrap_err();
        assert!(error.contains("TAR.GZ archive"));
        assert!(error.contains("damaged or invalid"));
        let _ = std::fs::remove_file(tar_path);
        let _ = std::fs::remove_file(zip_path);
    }

    #[test]
    fn password_protection_gets_a_clear_zip_error() {
        let error = zip_error(
            "locked.zip",
            "read entry",
            zip::result::ZipError::UnsupportedArchive("Password required to decrypt file".into()),
        );
        assert!(error.contains("password-protected"));
        assert!(error.contains("not supported"));
    }
}
