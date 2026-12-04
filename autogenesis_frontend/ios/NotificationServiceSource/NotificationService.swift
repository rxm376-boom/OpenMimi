// PICTURES IN IPHONE NOTIFICATIONS (MEDIA-AUDIT U8, Sep 28 2026).
//
// NOT YET PART OF THE XCODE PROJECT. iOS draws a picture in a notification
// only through a Notification Service Extension - a small second target in
// the app. The server already sends every picture (`Push.message/4`: APNs
// `mutable-content: 1` and the address in `fcm_options.image`); until this
// target exists an iPhone shows the words alone, exactly as before.
//
// To add it (on a Mac, in Xcode - steps also in MEDIA-AUDIT.html):
//   1. File > New > Target > Notification Service Extension, named
//      "NotificationService", language Swift, "Activate" the scheme: No.
//   2. Replace the NotificationService.swift Xcode made with this file.
//   3. Match the app: the same Team, iOS 13.0 deployment target, bundle id
//      com.mimiapps.mimi.NotificationService, and in the extension's
//      Info.plist set CFBundleShortVersionString to $(FLUTTER_BUILD_NAME) and
//      CFBundleVersion to $(FLUTTER_BUILD_NUMBER).
//   4. Runner > Build Phases: drag "Embed Foundation Extensions" above
//      "Thin Binary" (Flutter's known "Cycle inside Runner" build error).
//
// No Firebase code is needed here: the address is read off the payload and
// the picture fetched with URLSession. iOS attaches only JPEG, PNG and GIF,
// and a photo's grid thumbnail is WebP, so anything else is re-encoded as a
// JPEG first (iOS 14+ decodes WebP; on 13 the words go alone).

import UIKit
import UserNotifications

class NotificationService: UNNotificationServiceExtension {
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var bestAttempt: UNMutableNotificationContent?
    private var task: URLSessionDataTask?
    private var delivered = false

    override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        self.contentHandler = contentHandler
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
            contentHandler(request.content)
            return
        }
        bestAttempt = content

        guard
            let options = content.userInfo["fcm_options"] as? [String: Any],
            let address = options["image"] as? String,
            let url = URL(string: address),
            url.scheme == "https"
        else {
            deliver()
            return
        }

        task = URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            if let data = data, let attachment = NotificationService.attachment(from: data) {
                self?.bestAttempt?.attachments = [attachment]
            }
            self?.deliver()
        }
        task?.resume()
    }

    // iOS gives an extension about thirty seconds; past that, the words go
    // without the picture rather than not at all.
    override func serviceExtensionTimeWillExpire() {
        task?.cancel()
        deliver()
    }

    private func deliver() {
        guard !delivered, let handler = contentHandler, let content = bestAttempt else { return }
        delivered = true
        handler(content)
    }

    private static func attachment(from data: Data) -> UNNotificationAttachment? {
        var bytes = data
        var ext = "jpg"

        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            ext = "png"
        } else if data.starts(with: [0x47, 0x49, 0x46]) {
            ext = "gif"
        } else if !data.starts(with: [0xFF, 0xD8]) {
            // WebP (a photo's thumbnail) or anything else iOS will not attach.
            guard let image = UIImage(data: data), let jpeg = image.jpegData(compressionQuality: 0.85) else {
                return nil
            }
            bytes = jpeg
        }

        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(ext)
        do {
            try bytes.write(to: file)
            return try UNNotificationAttachment(identifier: "picture", url: file, options: nil)
        } catch {
            return nil
        }
    }
}
