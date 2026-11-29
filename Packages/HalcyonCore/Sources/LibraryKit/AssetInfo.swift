import Foundation

public enum MediaType: Sendable, Hashable { case image, video, other }

public struct AssetInfo: Sendable, Hashable, Identifiable {
    public let id: String
    public let creationDate: Date?
    public let modificationDate: Date?
    public let mediaType: MediaType
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let fileSize: Int64?
    public let isFavorite: Bool
    public let isScreenshot: Bool
    public let isInUserAlbum: Bool

    public init(
        id: String, creationDate: Date?, modificationDate: Date?, mediaType: MediaType,
        pixelWidth: Int, pixelHeight: Int, fileSize: Int64?,
        isFavorite: Bool, isScreenshot: Bool, isInUserAlbum: Bool
    ) {
        self.id = id
        self.creationDate = creationDate
        self.modificationDate = modificationDate
        self.mediaType = mediaType
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.fileSize = fileSize
        self.isFavorite = isFavorite
        self.isScreenshot = isScreenshot
        self.isInUserAlbum = isInUserAlbum
    }
}
