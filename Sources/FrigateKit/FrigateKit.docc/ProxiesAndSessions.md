# Proxies and sessions

Send Frigate's proxy auth headers, get through a proxy in front of Frigate, and keep a token session alive.

## Overview

Frigate checks auth on its authenticated port (8971). A proxy in front of it, or Frigate's own `proxy:` settings, can
add more checks. ``FrigateClient`` sends whatever headers those need on every request, the login included.

### Frigate's proxy secret

When the Frigate config sets `proxy.auth_secret`, every authenticated request on port 8971 needs that value in
`X-Proxy-Secret`, even one with a valid token. The login itself doesn't. Pass it in ``FrigateClient/ProxyAuth``:

```swift
let frigate = try FrigateClient(
    "https://nvr.example.com:8971",
    auth: .login(user: "viewer", password: password),
    proxy: .init(secret: proxySecret)
)
```

### User and role headers

With Frigate's own auth turned off, Frigate takes the user and role from the headers named in `proxy.header_map`. A
service that talks to Frigate directly, without going through the proxy, can send them itself:

```swift
let proxy = FrigateClient.ProxyAuth(
    secret: proxySecret,
    user: .init("Remote-User", "nvr-bot"),
    role: .init("Remote-Groups", "viewer")
)
let frigate = try FrigateClient("https://nvr.internal:8971", proxy: proxy)
```

Frigate believes these headers as sent, so keep the secret set and keep Frigate out of reach of anything else.

### Headers for a proxy in front of Frigate

`headers` adds anything else a proxy wants, such as an access service token:

```swift
let frigate = try FrigateClient(
    "https://nvr.example.com",
    auth: .login(user: "viewer", password: password),
    headers: ["CF-Access-Client-Id": clientID, "CF-Access-Client-Secret": clientSecret]
)
```

The client won't let them replace `User-Agent`, `Host`, `Content-Type`, `Content-Length`, or the `Authorization`
header its own auth uses. A `Cookie` here, such as a proxy's session cookie, works in both modes. With
``FrigateClient/TokenTransport/cookie`` it's sent ahead of Frigate's cookie.

A proxy that wants basic auth in front of Frigate's login needs `Authorization` for itself. Send the Frigate token as
a cookie instead, and put the proxy's credentials in `headers`:

```swift
let basic = "Basic " + Data("proxyuser:\(proxyPassword)".utf8).base64EncodedString()
let frigate = try FrigateClient(
    "https://nvr.example.com",
    auth: .login(user: "viewer", password: password),
    tokenTransport: .cookie,
    headers: ["Authorization": basic]
)
```

### Sessions that refresh themselves

Frigate only refreshes a token that comes in its session cookie. With ``FrigateClient/TokenTransport/cookie``, a call
made within `auth.refresh_time` (30 minutes by default) of the token's expiry gets a new token back, and the client
switches to it. ``FrigateClient/token`` always has the latest one to save:

```swift
let frigate = try FrigateClient("https://nvr.example.com:8971", auth: .token(saved), tokenTransport: .cookie)
_ = try await frigate.stats()
saved = frigate.token ?? saved
```

A token sent as `Authorization: Bearer` works until it expires, and then ``FrigateClient/Auth/login(user:password:token:)``
logs in again.

One difference: after a password change, Frigate refuses to refresh a cookie token issued before it, so that token
gets a 401 once it's inside the refresh window. A bearer token keeps working until it expires.

If you pass your own `URLSession`, the client tells it not to add stored cookies in cookie mode, so an older copy of
Frigate's cookie never goes along with the current one.

### Players and image views

Players and image loaders fetch URLs themselves, so they need the same headers. ``FrigateClient/requestHeaders()``
returns them, ready for a `URLRequest` or an image loader that takes headers:

```swift
var request = URLRequest(url: try frigate.snapshotURL(eventID))
for (name, value) in frigate.requestHeaders() {
    request.setValue(value, forHTTPHeaderField: name)
}
```

The token in them is a copy. A refresh that the player or loader gets back doesn't reach the client, so take fresh
headers after ``FrigateClient/token`` changes or a call fails with a 401. AVFoundation has no public option for
request headers; for `AVURLAsset`, cookie mode with `AVURLAssetHTTPCookiesKey` and an `HTTPCookie` made from
``FrigateClient/token`` is the documented route.

## Topics

- ``FrigateClient/ProxyAuth``
- ``FrigateClient/TokenTransport``
- ``FrigateClient/requestHeaders()``
