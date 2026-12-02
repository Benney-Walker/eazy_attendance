/// Result of trying to renew the access token with the refresh token.
enum TokenRefreshOutcome {
  /// A new access token was saved.
  refreshed,

  /// The backend refused the refresh token (expired, invalid, staff removed),
  /// or there is none: the session is over.
  rejected,

  /// The backend couldn't be used (no network, timeout, the proxy's error
  /// page, a server error). The session may still be valid, so it is kept.
  unavailable,
}
