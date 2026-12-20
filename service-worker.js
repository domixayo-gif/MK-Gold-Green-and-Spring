"use strict";

const CACHE_NAME = "mk-gold-pwa-v1";
const APP_SHELL = ["/", "/offline.html", "/icons/icon.svg"];

// Install only the public app shell. Never cache staff pages, API responses,
// authentication pages, or employee/visitor records.
self.addEventListener("install", event => {
  event.waitUntil(
    caches.open(CACHE_NAME)
      .then(cache => cache.addAll(APP_SHELL))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener("activate", event => {
  event.waitUntil(
    caches.keys()
      .then(keys => Promise.all(
        keys.filter(key => key !== CACHE_NAME).map(key => caches.delete(key))
      ))
      .then(() => self.clients.claim())
  );
});

self.addEventListener("fetch", event => {
  const request = event.request;
  if (request.method !== "GET") return;

  const url = new URL(request.url);
  if (url.origin !== self.location.origin) return;

  // Explicitly keep the staff portal online-only and out of all caches.
  if (url.pathname === "/staff.html" || url.pathname.startsWith("/rest/") ||
      url.pathname.startsWith("/auth/") || url.pathname.startsWith("/functions/")) {
    return;
  }

  if (request.mode === "navigate") {
    event.respondWith(
      fetch(request).catch(() => {
        if (url.pathname === "/") return caches.match("/");
        return caches.match("/offline.html");
      })
    );
    return;
  }

  if (["style", "script", "image", "font"].includes(request.destination)) {
    event.respondWith(
      caches.match(request).then(cached => cached || fetch(request).then(response => {
        if (response.ok) {
          const copy = response.clone();
          caches.open(CACHE_NAME).then(cache => cache.put(request, copy));
        }
        return response;
      }))
    );
  }
});
