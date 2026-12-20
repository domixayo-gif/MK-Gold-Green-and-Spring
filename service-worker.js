"use strict";

const CACHE_NAME = "mk-gold-pwa-v3-grain-brand";
const APP_ROOT = new URL("./", self.registration.scope);
const OFFLINE_PAGE = new URL("offline.html", APP_ROOT);
const APP_ICON = new URL("icons/icon.svg", APP_ROOT);
const STAFF_PAGE = new URL("staff.html", APP_ROOT);

// Cache only the public shell. Never cache the staff portal or private data.
self.addEventListener("install", event => {
  event.waitUntil(
    caches.open(CACHE_NAME)
      .then(cache => cache.addAll([APP_ROOT.href, OFFLINE_PAGE.href, APP_ICON.href]))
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

  // Staff login and all Supabase/API routes are online-only and never cached.
  if (url.pathname === STAFF_PAGE.pathname ||
      url.pathname.startsWith("/rest/") ||
      url.pathname.startsWith("/auth/") ||
      url.pathname.startsWith("/functions/")) {
    return;
  }

  if (request.mode === "navigate") {
    event.respondWith(
      fetch(request).catch(() => {
        if (url.pathname === APP_ROOT.pathname) return caches.match(APP_ROOT.href);
        return caches.match(OFFLINE_PAGE.href);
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
