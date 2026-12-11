#!/usr/bin/env python3
"""Canonical public URL and support-mailbox inputs for privacy/support packs."""

from __future__ import annotations

import ipaddress
import re
from urllib.parse import urlsplit, urlunsplit
from typing import Any


BASE_PLACEHOLDER = "__SC_PUBLIC_BASE_URL__"
EMAIL_PLACEHOLDER = "__SC_SUPPORT_EMAIL__"
LICENSE_PLACEHOLDER = "__SC_LICENSE_SERVICE_ORIGIN__"
PLACEHOLDERS = (BASE_PLACEHOLDER, EMAIL_PLACEHOLDER, LICENSE_PLACEHOLDER)
EMAIL = re.compile(
    r"^[A-Za-z0-9](?:[A-Za-z0-9._+-]{0,62}[A-Za-z0-9])?@"
    r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?"
    r"(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+$"
)
DOMAIN = re.compile(
    r"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?"
    r"(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$"
)
PATH = re.compile(r"^/[A-Za-z0-9._~/-]*$")
RESERVED_SUFFIXES = (".example", ".invalid", ".local", ".localhost", ".test")
RESERVED_EXAMPLE_DOMAINS = ("example.com", "example.net", "example.org")
SECRET_TOKEN_RE = re.compile(
    r"(?:gh[pousr]_|github_pat_|xox[baprs]-|sk_(?:live|test)_|sk-(?:live|test)-|"
    r"AKIA[0-9A-Z]{8}|AIza[0-9A-Za-z_-]{12})",
    re.I,
)


class PublicationInputError(ValueError):
    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.code = code


def _text(value: object, code: str) -> str:
    if not isinstance(value, str) or not value or value.strip() != value:
        raise PublicationInputError(code)
    return value


def _reserved_domain(value: str) -> bool:
    return value.endswith(RESERVED_SUFFIXES) or any(
        value == domain or value.endswith("." + domain) for domain in RESERVED_EXAMPLE_DOMAINS
    )


def _numeric_host_alias(value: str) -> bool:
    labels = value.split(".")
    return bool(labels) and all(re.fullmatch(r"(?:[0-9]+|0x[0-9a-f]+)", label, re.I)
                                for label in labels)


def normalize_base_url(value: str) -> str:
    raw = _text(value, "base-url")
    if (any(marker in raw for marker in PLACEHOLDERS) or not raw.isascii() or
            SECRET_TOKEN_RE.search(raw)):
        raise PublicationInputError("base-url")
    parsed = urlsplit(raw)
    try:
        port = parsed.port
    except ValueError as error:
        raise PublicationInputError("base-url") from error
    original_host = parsed.hostname or ""
    host = original_host.lower()
    if (parsed.scheme != "https" or not host or original_host != host or parsed.username or
            parsed.password or parsed.query or parsed.fragment or port not in (None, 443)):
        raise PublicationInputError("base-url")
    try:
        address = ipaddress.ip_address(host)
    except ValueError:
        if (not DOMAIN.fullmatch(host) or _reserved_domain(host) or _numeric_host_alias(host) or
                not re.search(r"[a-z]", host.rsplit(".", 1)[-1]) or
                "placeholder" in host or "changeme" in host):
            raise PublicationInputError("base-url")
    else:
        if (not address.is_global or address.is_loopback or address.is_private or
                address.is_link_local or address.is_multicast or address.is_reserved or
                address.is_unspecified):
            raise PublicationInputError("base-url")
    path = parsed.path or "/"
    if (not PATH.fullmatch(path) or "//" in path or
            any(part in {".", ".."} for part in path.split("/"))):
        raise PublicationInputError("base-url")
    if not path.endswith("/"):
        path += "/"
    netloc = "[" + host + "]" if ":" in host else host
    return urlunsplit(("https", netloc, path, "", ""))


def normalize_support_email(value: str) -> str:
    raw = _text(value, "support-email")
    if (any(marker in raw for marker in PLACEHOLDERS) or SECRET_TOKEN_RE.search(raw) or
            not EMAIL.fullmatch(raw)):
        raise PublicationInputError("support-email")
    local, domain = raw.rsplit("@", 1)
    if ".." in local:
        raise PublicationInputError("support-email")
    domain = domain.lower()
    if (domain == "localhost" or _reserved_domain(domain) or _numeric_host_alias(domain) or
            not re.search(r"[a-z]", domain.rsplit(".", 1)[-1]) or
            "placeholder" in domain or "changeme" in domain):
        raise PublicationInputError("support-email")
    return raw


def normalize_license_origin(value: str) -> str:
    normalized = normalize_base_url(value)
    parsed = urlsplit(normalized)
    if parsed.path != "/":
        raise PublicationInputError("license-origin")
    return normalized[:-1]


def publication_manifest(base: str, email: str, license_origin: str) -> dict[str, str]:
    return {
        "accountDeletionUrl": base + "account/delete/",
        "baseUrl": base,
        "licenseServiceOrigin": license_origin,
        "privacyUrl": base + "privacy/",
        "productUrl": base,
        "refundPolicyUrl": base + "refunds/",
        "supportEmail": email,
        "supportUrl": base + "support/",
        "termsUrl": base + "terms/",
    }


def publication_fields() -> set[str]:
    return set(publication_manifest("", "", ""))
