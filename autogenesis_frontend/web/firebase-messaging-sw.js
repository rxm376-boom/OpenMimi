importScripts("./firebase-public-config.js");
if (self.mimiFirebaseConfig) {
// Import the Firebase scripts needed for background messaging
importScripts("https://www.gstatic.com/firebasejs/10.7.1/firebase-app-compat.js");
importScripts("https://www.gstatic.com/firebasejs/10.7.1/firebase-messaging-compat.js");

// Initialize the Firebase app in the service worker
firebase.initializeApp(self.mimiFirebaseConfig);

// Retrieve an instance of Firebase Messaging so that it can handle background
// messages.
const messaging = firebase.messaging();

// UX-AUDIT-2 H1. Every push the server sends carries a `notification` block,
// and for those the Firebase SDK shows the notification ITSELF – with the
// event's address as its click target (`webpush.fcm_options.link`). This
// handler used to show a second copy of every one, which had no click target
// at all. It now shows a notification only for a data-only message, which the
// SDK does not display, and remembers where that one should open.
messaging.onBackgroundMessage((payload) => {
  if (payload.notification) return;

  const data = payload.data || {};
  const title = data.title || "Mimi";
  // Mimi's own words wear her star (Attribution.from_mimi?/1 on the server).
  const fromMimi = data.written_by === "mimi" || data.sender === "mimi";
  self.registration.showNotification(title, {
    body: data.body || "",
    icon: fromMimi ? "/icons/mimi-star-192.png" : "/icons/Icon-192.png",
    data: { url: data.link || "/" },
  });
});

// A tap on a notification this worker showed: focus a Mimi tab if one is
// open, otherwise open the address it carries.
self.addEventListener("notificationclick", (event) => {
  const url = event.notification?.data?.url;
  if (!url) return;
  event.notification.close();
  event.waitUntil(
    clients.matchAll({ type: "window", includeUncontrolled: true }).then((wins) => {
      for (const w of wins) {
        if ("focus" in w && w.url.startsWith(self.location.origin)) {
          w.navigate(url);
          return w.focus();
        }
      }
      return clients.openWindow(url);
    })
  );
});
}
