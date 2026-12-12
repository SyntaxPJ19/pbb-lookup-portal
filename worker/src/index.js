import { EMPLOYEES } from "./data.js";

const UNAVAILABLE_MESSAGE =
  "This PBB Lookup Portal is no longer available. Please contact the Personnel Section for assistance.";

const COOKIE_NAME = "pbb_session";
const MAX_SEARCH_RESULTS = 15;
const MIN_QUERY_LENGTH = 2;

const PIN_MAX_ATTEMPTS = 5;
const PIN_WINDOW_MS = 15 * 60 * 1000;
const SEARCH_MAX_REQUESTS = 60;
const SEARCH_WINDOW_MS = 60 * 1000;
const LOOKUP_MAX_REQUESTS = 30;
const LOOKUP_WINDOW_MS = 60 * 1000;

/**
 * Normalize text for resilient name matching while preserving original display values.
 * Handles uppercase, extra spaces, commas/periods, and Ñ/Ń variants.
 */
function normalizeForSearch(value) {
  return String(value || "")
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .replace(/[Ńń]/g, "N")
    .toUpperCase()
    .replace(/[.,]/g, " ")
    .replace(/\s+/g, " ")
    .trim();
}

// Precompute O(1) lookup map and normalized search index once per Worker isolate.
const EMPLOYEE_BY_ID = new Map();
const SEARCH_INDEX = EMPLOYEES.map((emp) => {
  const id = String(emp.id);
  EMPLOYEE_BY_ID.set(id, emp);
  return {
    id,
    name: emp.name,
    school: emp.school,
    normName: normalizeForSearch(emp.name),
  };
});

// In-memory per-isolate rate-limit store.
const rateLimits = new Map();

function pruneRateLimits(now) {
  if (rateLimits.size <= 1000) return;
  for (const [key, entry] of rateLimits.entries()) {
    if (entry.resetAt <= now) {
      rateLimits.delete(key);
    }
  }
}

function checkRateLimit(key, maxRequests, windowMs, now = Date.now()) {
  pruneRateLimits(now);
  const existing = rateLimits.get(key);
  if (!existing || existing.resetAt <= now) {
    const next = { count: 1, resetAt: now + windowMs };
    rateLimits.set(key, next);
    return { allowed: true, remaining: maxRequests - 1, retryAfterSeconds: 0 };
  }
  if (existing.count >= maxRequests) {
    const retryAfterSeconds = Math.max(1, Math.ceil((existing.resetAt - now) / 1000));
    return { allowed: false, remaining: 0, retryAfterSeconds };
  }
  existing.count += 1;
  return { allowed: true, remaining: maxRequests - existing.count, retryAfterSeconds: 0 };
}

function recordPinFailure(ip, now = Date.now()) {
  return checkRateLimit(`pin:${ip}`, PIN_MAX_ATTEMPTS, PIN_WINDOW_MS, now);
}

function isPinBlocked(ip, now = Date.now()) {
  const entry = rateLimits.get(`pin:${ip}`);
  if (!entry || entry.resetAt <= now) return { blocked: false, retryAfterSeconds: 0 };
  if (entry.count >= PIN_MAX_ATTEMPTS) {
    return {
      blocked: true,
      retryAfterSeconds: Math.max(1, Math.ceil((entry.resetAt - now) / 1000)),
    };
  }
  return { blocked: false, retryAfterSeconds: 0 };
}

function clearPinFailures(ip) {
  rateLimits.delete(`pin:${ip}`);
}

function getClientIp(request) {
  return (
    request.headers.get("CF-Connecting-IP") ||
    request.headers.get("X-Forwarded-For")?.split(",")[0]?.trim() ||
    "unknown"
  );
}

function securityHeaders(isApi = true) {
  const headers = new Headers({
    "X-Content-Type-Options": "nosniff",
    "X-Frame-Options": "DENY",
    "Referrer-Policy": "no-referrer",
    "Permissions-Policy": "geolocation=(), microphone=(), camera=()",
  });
  if (isApi) {
    headers.set("Cache-Control", "no-store, no-cache, must-revalidate, private");
    headers.set("Pragma", "no-cache");
  }
  return headers;
}

function jsonResponse(body, status = 200, extraHeaders = {}) {
  const headers = securityHeaders(true);
  headers.set("Content-Type", "application/json; charset=utf-8");
  for (const [k, v] of Object.entries(extraHeaders)) {
    headers.set(k, v);
  }
  return new Response(JSON.stringify(body), { status, headers });
}

function constantTimeEqual(a, b) {
  const enc = new TextEncoder();
  const bufA = enc.encode(String(a));
  const bufB = enc.encode(String(b));
  const maxLen = Math.max(bufA.length, bufB.length);
  let diff = bufA.length ^ bufB.length;
  for (let i = 0; i < maxLen; i += 1) {
    const byteA = i < bufA.length ? bufA[i] : 0;
    const byteB = i < bufB.length ? bufB[i] : 0;
    diff |= byteA ^ byteB;
  }
  return diff === 0;
}

function base64UrlEncode(bytes) {
  let binary = "";
  for (let i = 0; i < bytes.length; i += 1) {
    binary += String.fromCharCode(bytes[i]);
  }
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function base64UrlDecode(str) {
  const padded = str.replace(/-/g, "+").replace(/_/g, "/") + "===".slice((str.length + 3) % 4);
  const binary = atob(padded);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes;
}

async function importHmacKey(secret) {
  const enc = new TextEncoder();
  return crypto.subtle.importKey(
    "raw",
    enc.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign", "verify"]
  );
}

async function createSessionToken(secret, ttlSeconds) {
  const nowSec = Math.floor(Date.now() / 1000);
  const payload = {
    iat: nowSec,
    exp: nowSec + ttlSeconds,
    jti: crypto.randomUUID(),
  };
  const payloadBytes = new TextEncoder().encode(JSON.stringify(payload));
  const payloadB64 = base64UrlEncode(payloadBytes);
  const key = await importHmacKey(secret);
  const sigBuf = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(payloadB64));
  const sigB64 = base64UrlEncode(new Uint8Array(sigBuf));
  return `${payloadB64}.${sigB64}`;
}

async function verifySessionToken(token, secret) {
  if (!token || typeof token !== "string" || !secret) return false;
  const parts = token.split(".");
  if (parts.length !== 2) return false;
  const [payloadB64, sigB64] = parts;
  if (!payloadB64 || !sigB64) return false;

  try {
    const key = await importHmacKey(secret);
    const sigBytes = base64UrlDecode(sigB64);
    const validSig = await crypto.subtle.verify(
      "HMAC",
      key,
      sigBytes,
      new TextEncoder().encode(payloadB64)
    );
    if (!validSig) return false;

    const payloadJson = new TextDecoder().decode(base64UrlDecode(payloadB64));
    const payload = JSON.parse(payloadJson);
    const nowSec = Math.floor(Date.now() / 1000);
    if (typeof payload.exp !== "number" || payload.exp <= nowSec) {
      return false;
    }
    return true;
  } catch {
    return false;
  }
}

function getCookie(request, name) {
  const cookieHeader = request.headers.get("Cookie");
  if (!cookieHeader) return null;
  const pairs = cookieHeader.split(";");
  for (const pair of pairs) {
    const idx = pair.indexOf("=");
    if (idx === -1) continue;
    const k = pair.slice(0, idx).trim();
    if (k === name) {
      return decodeURIComponent(pair.slice(idx + 1).trim());
    }
  }
  return null;
}

function buildSessionCookie(request, value, maxAgeSeconds) {
  const url = new URL(request.url);
  const isHttps = url.protocol === "https:";
  const parts = [
    `${COOKIE_NAME}=${encodeURIComponent(value)}`,
    "Path=/",
    "HttpOnly",
    "SameSite=Strict",
    `Max-Age=${maxAgeSeconds}`,
  ];
  if (isHttps) {
    parts.push("Secure");
  }
  return parts.join("; ");
}

function isPortalUnavailable(env) {
  if (String(env.PORTAL_DISABLED || "").toLowerCase() === "true") {
    return true;
  }
  if (env.EXPIRES_AT) {
    const expiresMs = Date.parse(env.EXPIRES_AT);
    if (!Number.isNaN(expiresMs) && Date.now() > expiresMs) {
      return true;
    }
  }
  return false;
}

function isSearchDisabled(env) {
  return String(env.SEARCH_DISABLED || "").toLowerCase() === "true";
}

function getSessionTtl(env) {
  const parsed = Number.parseInt(env.SESSION_TTL_SECONDS || "1800", 10);
  return Number.isFinite(parsed) && parsed > 0 ? parsed : 1800;
}

async function requireSession(request, env) {
  if (!env.SESSION_SECRET) {
    return { ok: false, response: jsonResponse({ ok: false, error: "Server configuration error." }, 503) };
  }
  const token = getCookie(request, COOKIE_NAME);
  const valid = await verifySessionToken(token, env.SESSION_SECRET);
  if (!valid) {
    return {
      ok: false,
      response: jsonResponse(
        { ok: false, authenticated: false, error: "Session expired or unauthorized. Please enter your PIN." },
        401,
        { "Set-Cookie": buildSessionCookie(request, "", 0) }
      ),
    };
  }
  return { ok: true };
}

async function handleStatus(request, env) {
  const token = getCookie(request, COOKIE_NAME);
  const authenticated = env.SESSION_SECRET ? await verifySessionToken(token, env.SESSION_SECRET) : false;
  return jsonResponse({
    ok: true,
    authenticated,
    searchDisabled: isSearchDisabled(env),
  });
}

async function handleVerifyPin(request, env) {
  if (!env.ACCESS_PIN || !env.SESSION_SECRET) {
    return jsonResponse({ ok: false, error: "Portal authentication is not configured." }, 503);
  }

  const ip = getClientIp(request);
  const blockStatus = isPinBlocked(ip);
  if (blockStatus.blocked) {
    return jsonResponse(
      {
        ok: false,
        error: "Too many incorrect PIN attempts. Please wait 15 minutes before trying again.",
      },
      429,
      { "Retry-After": String(blockStatus.retryAfterSeconds) }
    );
  }

  let body;
  try {
    body = await request.json();
  } catch {
    return jsonResponse({ ok: false, error: "Invalid request payload." }, 400);
  }

  const pin = typeof body?.pin === "string" ? body.pin.trim() : "";
  if (!/^\d{6}$/.test(pin)) {
    return jsonResponse({ ok: false, error: "Please enter a valid 6-digit numeric PIN." }, 400);
  }

  if (!constantTimeEqual(pin, env.ACCESS_PIN)) {
    const failure = recordPinFailure(ip);
    if (!failure.allowed) {
      return jsonResponse(
        {
          ok: false,
          error: "Too many incorrect PIN attempts. Please wait 15 minutes before trying again.",
        },
        429,
        { "Retry-After": String(failure.retryAfterSeconds) }
      );
    }
    return jsonResponse(
      { ok: false, error: "Incorrect PIN. Please verify and try again." },
      401
    );
  }

  clearPinFailures(ip);
  const ttl = getSessionTtl(env);
  const token = await createSessionToken(env.SESSION_SECRET, ttl);

  return jsonResponse(
    {
      ok: true,
      authenticated: true,
      expiresInSeconds: ttl,
    },
    200,
    { "Set-Cookie": buildSessionCookie(request, token, ttl) }
  );
}

function handleLogout(request) {
  return jsonResponse(
    { ok: true, authenticated: false },
    200,
    { "Set-Cookie": buildSessionCookie(request, "", 0) }
  );
}

async function handleSearch(request, env, url) {
  const auth = await requireSession(request, env);
  if (!auth.ok) return auth.response;

  if (isSearchDisabled(env)) {
    return jsonResponse(
      { ok: false, error: "Employee search is temporarily disabled. Please try again later." },
      503
    );
  }

  const ip = getClientIp(request);
  const limit = checkRateLimit(`search:${ip}`, SEARCH_MAX_REQUESTS, SEARCH_WINDOW_MS);
  if (!limit.allowed) {
    return jsonResponse(
      { ok: false, error: "Too many search requests. Please slow down and try again." },
      429,
      { "Retry-After": String(limit.retryAfterSeconds) }
    );
  }

  const rawQuery = (url.searchParams.get("q") || "").slice(0, 120);
  const normQuery = normalizeForSearch(rawQuery);
  const compactLength = normQuery.replace(/\s+/g, "").length;

  if (compactLength < MIN_QUERY_LENGTH) {
    return jsonResponse({ ok: true, results: [] });
  }

  const tokens = normQuery.split(" ").filter(Boolean);
  const prefixMatches = [];
  const otherMatches = [];

  for (const item of SEARCH_INDEX) {
    let allTokensMatch = true;
    for (const token of tokens) {
      if (!item.normName.includes(token)) {
        allTokensMatch = false;
        break;
      }
    }
    if (!allTokensMatch) continue;

    const entry = {
      id: item.id,
      name: item.name,
      school: item.school,
    };

    if (item.normName.startsWith(tokens[0])) {
      prefixMatches.push(entry);
    } else {
      otherMatches.push(entry);
    }
  }

  const combined = prefixMatches.concat(otherMatches).slice(0, MAX_SEARCH_RESULTS);
  return jsonResponse({ ok: true, results: combined });
}

async function handleGetEmployee(request, env, id) {
  const auth = await requireSession(request, env);
  if (!auth.ok) return auth.response;

  if (isSearchDisabled(env)) {
    return jsonResponse(
      { ok: false, error: "Employee search is temporarily disabled. Please try again later." },
      503
    );
  }

  const ip = getClientIp(request);
  const limit = checkRateLimit(`lookup:${ip}`, LOOKUP_MAX_REQUESTS, LOOKUP_WINDOW_MS);
  if (!limit.allowed) {
    return jsonResponse(
      { ok: false, error: "Too many lookup requests. Please wait a moment and try again." },
      429,
      { "Retry-After": String(limit.retryAfterSeconds) }
    );
  }

  let cleanId;
  try {
    cleanId = decodeURIComponent(id || "").trim();
  } catch {
    return jsonResponse({ ok: false, error: "Employee record not found." }, 404);
  }
  const employee = EMPLOYEE_BY_ID.get(cleanId);
  if (!employee) {
    return jsonResponse({ ok: false, error: "Employee record not found." }, 404);
  }

  return jsonResponse({
    ok: true,
    employee: {
      id: String(employee.id),
      name: employee.name || "Not Available",
      school: employee.school || "Not Available",
      salaryGrade: employee.salaryGrade || "Not Available",
      stepIncrement: employee.stepIncrement || "Not Available",
      monthlySalary: employee.monthlySalary || "Not Available",
      pbbGross: employee.pbbGross || "Not Available",
    },
  });
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const { pathname } = url;

    if (pathname.startsWith("/api/")) {
      if (isPortalUnavailable(env)) {
        return jsonResponse(
          { ok: false, unavailable: true, error: UNAVAILABLE_MESSAGE },
          410
        );
      }

      if (pathname === "/api/status" && request.method === "GET") {
        return handleStatus(request, env);
      }
      if (pathname === "/api/auth/verify" && request.method === "POST") {
        return handleVerifyPin(request, env);
      }
      if (pathname === "/api/auth/logout" && request.method === "POST") {
        return handleLogout(request);
      }
      if (pathname === "/api/employees/search" && request.method === "GET") {
        return handleSearch(request, env, url);
      }
      if (pathname.startsWith("/api/employees/") && request.method === "GET") {
        const id = pathname.slice("/api/employees/".length);
        if (!id || id.includes("/")) {
          return jsonResponse({ ok: false, error: "Employee record not found." }, 404);
        }
        return handleGetEmployee(request, env, id);
      }

      return jsonResponse({ ok: false, error: "Endpoint not found." }, 404);
    }

    // Serve static frontend assets if ASSETS binding is configured
    if (env.ASSETS) {
      const assetResponse = await env.ASSETS.fetch(request);
      const headers = new Headers(assetResponse.headers);
      for (const [k, v] of securityHeaders(false).entries()) {
        headers.set(k, v);
      }
      headers.set(
        "Content-Security-Policy",
        "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; object-src 'none'; base-uri 'self'; frame-ancestors 'none'; form-action 'self'"
      );
      return new Response(assetResponse.body, {
        status: assetResponse.status,
        statusText: assetResponse.statusText,
        headers,
      });
    }

    return new Response("Not Found", { status: 404, headers: securityHeaders(false) });
  },
};
