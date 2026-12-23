# SPDX-License-Identifier: MIT
"""Rungic Link: the phone gateway a paired computer talks to (docs/123-rungic-link.md).

  protocol   frames, error codes, ALPN names and grants (§3, §5)
  identity   the phone's certificate and key, paired computers in peers.json (§1)
  pairing    numeric-comparison pairing (§4) and the Confirmer a UI implements
  backends   the phone's existing interfaces: platform bridge (status, SMS), CallDaemon, rungic-remote
  events     where pushed events come from: interim pollers behind EventSource (§5)
  gateway    the TLS server, ALPN dispatch, rl-ctl/rl-audio/rl-rdp, the local control socket
  pairing_page  the phone's 连接电脑 page (Agent app settings, through the voice service): pairing
             mode while it is open, the paired computers, their grants, removing one
  push       push to an away iPhone through the push relay: sealing, the pinned relay client (docs/125)
  client     a reference client for tests and debugging (rungic-link-client)

Only the standard library: the phone's Python has no `cryptography`; certificates come from the
openssl command and are compared by the SHA-256 of their DER, never parsed. Push sealing uses
libcrypto's AES-256-GCM through ctypes (push.py).
"""
