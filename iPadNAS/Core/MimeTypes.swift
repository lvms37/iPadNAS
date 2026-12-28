import Foundation

enum MimeTypes {
    private static let map: [String: String] = [
        // Web / Text
        "html": "text/html; charset=utf-8",
        "htm": "text/html; charset=utf-8",
        "css": "text/css; charset=utf-8",
        "js": "application/javascript; charset=utf-8",
        "json": "application/json; charset=utf-8",
        "xml": "application/xml; charset=utf-8",
        "txt": "text/plain; charset=utf-8",
        "md": "text/markdown; charset=utf-8",
        "csv": "text/csv; charset=utf-8",
        "log": "text/plain; charset=utf-8",
        "swift": "text/plain; charset=utf-8",
        "py": "text/plain; charset=utf-8",
        "ts": "text/plain; charset=utf-8",
        // Images
        "png": "image/png",
        "jpg": "image/jpeg",
        "jpeg": "image/jpeg",
        "gif": "image/gif",
        "webp": "image/webp",
        "svg": "image/svg+xml",
        "bmp": "image/bmp",
        "heic": "image/heic",
        "heif": "image/heif",
        "ico": "image/x-icon",
        // Video / Audio
        "mp4": "video/mp4",
        "m4v": "video/x-m4v",
        "mov": "video/quicktime",
        "webm": "video/webm",
        "mkv": "video/x-matroska",
        "mp3": "audio/mpeg",
        "m4a": "audio/mp4",
        "wav": "audio/wav",
        "flac": "audio/flac",
        "ogg": "audio/ogg",
        // Documents / Archives
        "pdf": "application/pdf",
        "zip": "application/zip",
        "tar": "application/x-tar",
        "gz": "application/gzip",
        "7z": "application/x-7z-compressed",
        "doc": "application/msword",
        "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "xls": "application/vnd.ms-excel",
        "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "ppt": "application/vnd.ms-powerpoint",
        "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation"
    ]

    static func forExtension(_ ext: String) -> String {
        map[ext.lowercased()] ?? "application/octet-stream"
    }

    static func forURL(_ url: URL) -> String {
        forExtension(url.pathExtension)
    }

    static func category(forExtension ext: String) -> String {
        let lower = ext.lowercased()
        if ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "svg"].contains(lower) {
            return "image"
        }
        if ["mp4", "m4v", "mov", "webm", "mkv"].contains(lower) {
            return "video"
        }
        if ["mp3", "m4a", "wav", "flac", "ogg"].contains(lower) {
            return "audio"
        }
        if lower == "pdf" {
            return "pdf"
        }
        if ["txt", "md", "csv", "json", "xml", "log", "swift", "py", "js", "ts", "html", "css"].contains(lower) {
            return "text"
        }
        return "other"
    }
}
