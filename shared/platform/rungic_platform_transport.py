# SPDX-License-Identifier: MIT
"""Device services and presentation use separate endpoints, with no retry or UI fallback.

A future native backend may implement the same device contract. RUNGIC_DEVICE_SOCKET
selects that backend; RUNGIC_PLATFORM_SOCKET remains an explicit legacy/test override. Its reserved
value device-backend says there is no platform bridge beside this gateway (it runs on another host,
docs/126 §11): every request, `status` included (docs/126 §6), goes to the device backend.
"""
import json
import os
import socket
import time

import rungic_services

UI_DEFAULT = '/mnt/android-wayland/platform.sock'
DEVICE_DEFAULT = '\0com.rungic.device.v1'
DEVICE_ONLY = 'device-backend'         # RUNGIC_PLATFORM_SOCKET: no platform bridge, only the device backend
DEVICE_OPS = frozenset(('network-get', 'wifi', 'network-wifi', 'bluetooth', 'telephony',
                        'sms', 'container-memory', 'screen-timeout', 'desktop-boost', 'desktop-show',
                        'keyguard-key', 'device-status', 'screen-start', 'screen-stop', 'display-state',
                        'display-wake', 'files-list', 'files-read', 'files-write'))
# Requests followed or answered by raw bytes (open_device): the shared-storage files of docs/124 §7.4.
STREAM_OPS = frozenset(('files-read', 'files-write'))
DEVICE_TOPICS = frozenset(('network', 'bluetooth', 'telephony', 'display'))


class ResponseTooLarge(ValueError):
    """The backend response exceeds the caller's size limit."""


def endpoint(data, ui_socket=None):
    ui = ui_socket or os.environ.get('RUNGIC_PLATFORM_SOCKET', UI_DEFAULT)
    if ui == DEVICE_ONLY:
        return os.environ.get('RUNGIC_DEVICE_SOCKET') or DEVICE_DEFAULT
    device = data.get('op') in DEVICE_OPS
    if data.get('op') == 'watch':
        topics = data.get('topics', ())
        device = bool(topics) and set(topics).issubset(DEVICE_TOPICS)
    if not device:
        return ui
    # An explicit old endpoint is useful for older installations and contract stand-ins.
    # It is a configured destination, never a fallback after an ambiguous submission.
    return os.environ.get('RUNGIC_DEVICE_SOCKET') or (ui if ui != UI_DEFAULT else DEVICE_DEFAULT)


def _connect(path, payload, timeout):
    if path == DEVICE_DEFAULT:
        # The device backend: root's abstract socket (root 授权) or 127.0.0.1 after the token's
        # handshake (有线/无线授权); rungic_services, docs/126 §3.
        conn = rungic_services.connect(path[1:], timeout, uid=0, refused='Unexpected device backend identity')
    else:
        conn = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            conn.settimeout(timeout)
            conn.connect(path)
        except BaseException:
            conn.close()
            raise
    try:
        conn.sendall(payload)
    except BaseException:
        conn.close()
        raise
    return conn


def open_device(data, timeout=30, *, ui_socket=None):
    """A STREAM_OPS request sent; the connected socket is the caller's (its reply line and any raw
    bytes after it, or the raw bytes to send after the request). Same endpoint and identity check
    as request()."""
    if data.get('op') not in STREAM_OPS:
        raise ValueError('Not a streaming device operation')
    payload = json.dumps(data, ensure_ascii=False).encode() + b'\n'
    if len(payload) > 524288:
        raise ValueError('Device request too large')
    return _connect(endpoint(data, ui_socket), payload, timeout)


def request(data, timeout=4, *, ui_socket=None, limit=524288):
    path = endpoint(data, ui_socket)
    payload = json.dumps(data, ensure_ascii=False).encode() + b'\n'
    if len(payload) > 524288:
        raise ValueError('Device request too large')
    deadline = time.monotonic() + timeout
    with _connect(path, payload, timeout) as conn:
        raw = bytearray()
        while b'\n' not in raw:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError('Device backend timed out; outcome may be unknown, do not retry automatically')
            conn.settimeout(remaining)
            part = conn.recv(min(65536, limit + 1 - len(raw)))
            if not part:
                raise ConnectionError('Device backend disconnected; outcome may be unknown, do not retry automatically')
            raw.extend(part)
            if len(raw) > limit:
                raise ResponseTooLarge('Device response too large')
    result = json.loads(raw.split(b'\n', 1)[0])
    if not isinstance(result, dict):
        raise ValueError('Invalid device response: expected an object')
    return result
