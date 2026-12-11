const encoder = new TextEncoder();

export async function hmacSha256Hex(
  secret: string,
  payload: string,
): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const sig = await crypto.subtle.sign("HMAC", key, encoder.encode(payload));
  return Array.from(new Uint8Array(sig))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

export function timingSafeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let mismatch = 0;
  for (let i = 0; i < a.length; i++) {
    mismatch |= a.charCodeAt(i) ^ b.charCodeAt(i);
  }
  return mismatch === 0;
}

export function parsePaymongoSignatureHeader(
  header: string | null,
): { t: string; te: string; li: string } | null {
  if (!header) return null;
  const parts: Record<string, string> = { t: "", te: "", li: "" };
  for (const piece of header.split(",")) {
    const idx = piece.indexOf("=");
    if (idx <= 0) continue;
    const key = piece.slice(0, idx).trim();
    const value = piece.slice(idx + 1).trim();
    if (key === "t" || key === "te" || key === "li") parts[key] = value;
  }
  if (!parts.t) return null;
  return { t: parts.t, te: parts.te, li: parts.li };
}

export async function verifyPaymongoSignature(opts: {
  rawBody: string;
  header: string | null;
  secret: string;
}): Promise<boolean> {
  const parsed = parsePaymongoSignatureHeader(opts.header);
  if (!parsed) return false;
  const secret = opts.secret.trim();
  if (!secret) return false;
  const signedWithTimestamp = await hmacSha256Hex(
    secret,
    `${parsed.t}.${opts.rawBody}`,
  );
  const signedBodyOnly = await hmacSha256Hex(secret, opts.rawBody);
  const te = parsed.te.toLowerCase();
  const li = parsed.li.toLowerCase();
  const candidates = [signedWithTimestamp.toLowerCase(), signedBodyOnly.toLowerCase()];
  return candidates.some(
    (got) =>
      (te.length > 0 && timingSafeEqual(te, got)) ||
      (li.length > 0 && timingSafeEqual(li, got)),
  );
}

export type PaymongoEvent = {
  eventKey: string;
  eventType: string;
  sessionId: string | null;
  paymentId: string | null;
  amountCentavos: number | null;
  currency: string;
  metadataOrderId: string | null;
};

function asRecord(value: unknown): Record<string, unknown> | null {
  if (value && typeof value === "object" && !Array.isArray(value)) {
    return value as Record<string, unknown>;
  }
  return null;
}

function readString(value: unknown): string | null {
  if (typeof value === "string" && value.trim()) return value.trim();
  return null;
}

function readUuid(value: unknown): string | null {
  const text = readString(value);
  if (!text) return null;
  return /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i
    .test(text)
    ? text
    : null;
}

function firstPayment(attrs: Record<string, unknown> | null): Record<string, unknown> | null {
  if (!attrs) return null;
  const payments = attrs.payments;
  if (!Array.isArray(payments) || payments.length === 0) return null;
  const first = asRecord(payments[0]);
  if (!first) return null;
  return asRecord(first.data) ?? first;
}

function readAmount(value: unknown): number | null {
  if (typeof value === "number" && Number.isFinite(value)) return Math.round(value);
  if (typeof value === "string" && value.trim()) {
    const parsed = Number(value);
    if (Number.isFinite(parsed)) return Math.round(parsed);
  }
  return null;
}

function lineItemsAmount(attrs: Record<string, unknown> | null): number | null {
  if (!attrs || !Array.isArray(attrs.line_items)) return null;
  let total = 0;
  let found = false;
  for (const raw of attrs.line_items) {
    const item = asRecord(raw);
    if (!item) continue;
    const amount = readAmount(item.amount);
    if (amount == null) continue;
    const qty = readAmount(item.quantity) ?? 1;
    total += amount * qty;
    found = true;
  }
  return found ? total : null;
}

export function parsePaymongoEvent(raw: unknown): PaymongoEvent | null {
  const root = asRecord(raw);
  if (!root) return null;

  const data = asRecord(root.data);
  const attributesWrapper = asRecord(data?.attributes);

  const attrType = readString(attributesWrapper?.type);
  const dataType = readString(data?.type);
  const eventType =
    attrType && attrType.includes(".")
      ? attrType
      : dataType && dataType.includes(".")
      ? dataType
      : attrType ?? dataType ?? readString(root.type) ?? "";

  const sessionFromNew = asRecord(data?.data);
  const sessionFromClassic = asRecord(attributesWrapper?.data);
  const session =
    (sessionFromNew && (readString(sessionFromNew.id)?.startsWith("cs_") ||
      sessionFromNew.type === "checkout_session"))
      ? sessionFromNew
      : sessionFromClassic &&
          (readString(sessionFromClassic.id)?.startsWith("cs_") ||
            sessionFromClassic.type === "checkout_session")
      ? sessionFromClassic
      : sessionFromNew ?? sessionFromClassic;

  const sessionAttrs = asRecord(session?.attributes);
  const paymentObj = firstPayment(sessionAttrs) ?? asRecord(session);
  const paymentAttrs = asRecord(paymentObj?.attributes) ?? paymentObj;

  const sessionId =
    readString(session?.id)?.startsWith("cs_")
      ? readString(session?.id)
      : readString(sessionAttrs?.checkout_session_id) ??
        readString(paymentAttrs?.checkout_session_id);

  const paymentId =
    readString(paymentObj?.id)?.startsWith("pay_")
      ? readString(paymentObj?.id)
      : readString(paymentAttrs?.id)?.startsWith("pay_")
      ? readString(paymentAttrs?.id)
      : null;

  const amountCentavos =
    readAmount(paymentAttrs?.amount) ??
    readAmount(sessionAttrs?.amount) ??
    lineItemsAmount(sessionAttrs);

  const currency =
    readString(paymentAttrs?.currency) ??
    readString(sessionAttrs?.currency) ??
    "PHP";

  const metadata = asRecord(sessionAttrs?.metadata) ?? asRecord(paymentAttrs?.metadata);
  const metadataOrderId = readUuid(metadata?.order_id);

  const eventId =
    readString(data?.id) ??
    readString(root.id) ??
    `${eventType}:${sessionId ?? "none"}:${paymentId ?? "none"}`;

  if (!eventType) return null;

  return {
    eventKey: eventId,
    eventType,
    sessionId: sessionId,
    paymentId,
    amountCentavos,
    currency: currency.toUpperCase(),
    metadataOrderId,
  };
}

const PAID_STATUSES = new Set(["paid", "succeeded"]);
const FAILED_STATUSES = new Set(["failed", "cancelled", "canceled"]);
const EXPIRED_STATUSES = new Set(["expired"]);
const IN_FLIGHT_STATUSES = new Set([
  "pending",
  "processing",
  "awaiting_next_action",
  "awaiting_payment_method",
  "unpaid",
]);

export type CheckoutSessionOutcome = {
  outcome: "paid" | "expired" | "failed" | "pending";
  sessionId: string | null;
  paymentId: string | null;
  amountCentavos: number | null;
  currency: string;
  metadataOrderId: string | null;
  sessionStatus: string;
};

function unwrapResource(
  raw: unknown,
): Record<string, unknown> | null {
  const value = asRecord(raw);
  if (!value) return null;
  return asRecord(value.data) ?? value;
}

function resourceAttrs(
  raw: Record<string, unknown> | null,
): Record<string, unknown> | null {
  if (!raw) return null;
  return asRecord(raw.attributes) ?? raw;
}

function asPaymentList(value: unknown): unknown[] {
  if (Array.isArray(value)) return value;
  const wrapped = asRecord(value);
  if (wrapped && Array.isArray(wrapped.data)) return wrapped.data;
  return [];
}

function collectPaymentRecords(
  attrs: Record<string, unknown> | null,
): unknown[] {
  const records: unknown[] = [];
  if (!attrs) return records;
  records.push(...asPaymentList(attrs.payments));
  const intent = unwrapResource(attrs.payment_intent);
  const intentAttrs = resourceAttrs(intent);
  if (intentAttrs) records.push(...asPaymentList(intentAttrs.payments));
  return records;
}

export function paymentIntentIdFromCheckout(
  payload: unknown,
): string | null {
  const root = asRecord(payload);
  const data = asRecord(root?.data) ?? root;
  const attrs = asRecord(data?.attributes);
  const raw = attrs?.payment_intent;
  if (typeof raw === "string" && raw.startsWith("pi_")) return raw;
  const intent = unwrapResource(raw);
  const id = readString(intent?.id);
  return id?.startsWith("pi_") ? id : null;
}

function intentStatusOf(attrs: Record<string, unknown> | null): string {
  const intent = unwrapResource(attrs?.payment_intent);
  const intentAttrs = resourceAttrs(intent);
  return (readString(intentAttrs?.status) ?? "").toLowerCase();
}

function intentAmountOf(attrs: Record<string, unknown> | null): number | null {
  const intent = unwrapResource(attrs?.payment_intent);
  const intentAttrs = resourceAttrs(intent);
  return readAmount(intentAttrs?.amount);
}

/** PayMongo resets the intent to awaiting_payment_method after a failed attempt. */
function intentHasRecordedFailure(attrs: Record<string, unknown> | null): boolean {
  const intent = unwrapResource(attrs?.payment_intent);
  const intentAttrs = resourceAttrs(intent);
  const err = intentAttrs?.last_payment_error;
  return err != null && typeof err === "object";
}

function paymentRecordStatus(raw: unknown): string {
  const resource = unwrapResource(raw);
  const attrs = resourceAttrs(resource);
  return (readString(attrs?.status) ?? "").toLowerCase();
}

function paymentRecordId(raw: unknown): string | null {
  const resource = unwrapResource(raw);
  const id = readString(resource?.id);
  if (id?.startsWith("pay_")) return id;
  const attrs = resourceAttrs(resource);
  const attrId = readString(attrs?.id);
  return attrId?.startsWith("pay_") ? attrId : null;
}

function paymentRecordAmount(raw: unknown): number | null {
  const attrs = resourceAttrs(unwrapResource(raw));
  return readAmount(attrs?.amount);
}

function paymentRecordCurrency(raw: unknown): string | null {
  const attrs = resourceAttrs(unwrapResource(raw));
  return readString(attrs?.currency);
}

/**
 * PayMongo checkout sessions are `active` or `expired`. Payment success lives
 * on `payments[].status` / `payment_intent.status`, not the session status.
 * `inactive` means the session can no longer accept payment — it is not
 * proof of expiry or failure, and a paid payment may already exist.
 */
export function checkoutSessionOutcome(
  payload: unknown,
): CheckoutSessionOutcome {
  const root = asRecord(payload);
  const data = asRecord(root?.data) ?? root;
  const attrs = asRecord(data?.attributes);
  const sessionId = readString(data?.id)?.startsWith("cs_")
    ? readString(data?.id)
    : null;
  const sessionStatus = (readString(attrs?.status) ?? "").toLowerCase();
  const metadata = asRecord(attrs?.metadata);
  const metadataOrderId = readUuid(metadata?.order_id);
  const payments = collectPaymentRecords(attrs);
  const intentStatus = intentStatusOf(attrs);
  const paidPayment = payments.find((item) =>
    PAID_STATUSES.has(paymentRecordStatus(item))
  );
  const currency = (
    (paidPayment ? paymentRecordCurrency(paidPayment) : null) ??
    readString(resourceAttrs(unwrapResource(attrs?.payment_intent))?.currency) ??
    readString(attrs?.currency) ??
    "PHP"
  ).toUpperCase();
  const amountCentavos = (paidPayment
    ? paymentRecordAmount(paidPayment)
    : null) ??
    intentAmountOf(attrs) ??
    readAmount(attrs?.amount) ??
    lineItemsAmount(attrs);
  const paymentId = (paidPayment ? paymentRecordId(paidPayment) : null) ??
    payments.map(paymentRecordId).find((id) => id != null) ??
    null;

  const base = {
    sessionId,
    paymentId,
    amountCentavos,
    currency,
    metadataOrderId,
    sessionStatus,
  };

  if (
    paidPayment ||
    PAID_STATUSES.has(intentStatus) ||
    PAID_STATUSES.has(sessionStatus)
  ) {
    return { ...base, outcome: "paid" };
  }

  const sessionExpired = sessionStatus === "expired";
  const hasFailed = FAILED_STATUSES.has(intentStatus) ||
    payments.some((item) => FAILED_STATUSES.has(paymentRecordStatus(item))) ||
    intentHasRecordedFailure(attrs);
  const hasExpiredPayment = EXPIRED_STATUSES.has(intentStatus) ||
    payments.some((item) => EXPIRED_STATUSES.has(paymentRecordStatus(item)));

  const inFlight = !hasFailed && !hasExpiredPayment &&
    (IN_FLIGHT_STATUSES.has(intentStatus) ||
      payments.some((item) => IN_FLIGHT_STATUSES.has(paymentRecordStatus(item))));
  if (inFlight) {
    return { ...base, outcome: "pending" };
  }

  // Active sessions stay retryable in PayMongo, but a terminal failed/expired
  // attempt must still be reported for merchant reconciliation.
  if (!sessionExpired && sessionStatus !== "inactive") {
    if (hasFailed) {
      const failedPayment = payments.find((item) =>
        FAILED_STATUSES.has(paymentRecordStatus(item))
      );
      return {
        ...base,
        outcome: "failed",
        paymentId: paymentId ?? paymentRecordId(failedPayment ?? null),
      };
    }
    if (hasExpiredPayment || sessionStatus === "expired") {
      return { ...base, outcome: "expired" };
    }
    return { ...base, outcome: "pending" };
  }

  if (sessionExpired && (hasExpiredPayment || payments.length === 0)) {
    return { ...base, outcome: "expired" };
  }
  if (hasFailed) {
    return { ...base, outcome: "failed" };
  }
  if (sessionExpired || hasExpiredPayment) {
    return { ...base, outcome: "expired" };
  }

  // `inactive` with no payments yet is a race after authorization, not expiry.
  return { ...base, outcome: "pending" };
}

/**
 * After the buyer returns from hosted PayMongo checkout, a failed attempt may
 * still leave the session `active` (retryable in PayMongo). ThriftLine must
 * still release inventory once the payment record is terminal failed.
 */
export function reconcileHostedCheckoutOutcome(
  parsed: CheckoutSessionOutcome,
  sessionPayload: unknown,
): CheckoutSessionOutcome {
  if (
    parsed.outcome === "paid" ||
    parsed.outcome === "expired" ||
    parsed.outcome === "failed"
  ) {
    return parsed;
  }

  const root = asRecord(sessionPayload);
  const data = asRecord(root?.data) ?? root;
  const attrs = asRecord(data?.attributes);
  const payments = collectPaymentRecords(attrs);
  const intentStatus = intentStatusOf(attrs);
  const sessionStatus = (readString(attrs?.status) ?? parsed.sessionStatus)
    .toLowerCase();

  const hasPaid = PAID_STATUSES.has(intentStatus) ||
    payments.some((item) => PAID_STATUSES.has(paymentRecordStatus(item)));
  if (hasPaid) {
    return { ...parsed, outcome: "paid" };
  }

  const inFlight = IN_FLIGHT_STATUSES.has(intentStatus) ||
    payments.some((item) => IN_FLIGHT_STATUSES.has(paymentRecordStatus(item)));
  if (inFlight) {
    return parsed;
  }

  const hasFailed = FAILED_STATUSES.has(intentStatus) ||
    payments.some((item) => FAILED_STATUSES.has(paymentRecordStatus(item))) ||
    intentHasRecordedFailure(attrs);
  if (hasFailed) {
    const failedPayment = payments.find((item) =>
      FAILED_STATUSES.has(paymentRecordStatus(item))
    );
    return {
      ...parsed,
      outcome: "failed",
      paymentId: parsed.paymentId ?? paymentRecordId(failedPayment ?? null),
    };
  }

  const hasExpired = EXPIRED_STATUSES.has(intentStatus) ||
    payments.some((item) => EXPIRED_STATUSES.has(paymentRecordStatus(item)));
  if (hasExpired || sessionStatus === "expired") {
    return { ...parsed, outcome: "expired" };
  }

  return parsed;
}

export function isPaymongoCheckoutUrl(url: string): boolean {
  try {
    const parsed = new URL(url);
    return (
      parsed.protocol === "https:" &&
      (parsed.hostname === "checkout.paymongo.com" ||
        parsed.hostname.endsWith(".paymongo.com"))
    );
  } catch {
    return false;
  }
}

export function basicAuthHeader(secretKey: string): string {
  return `Basic ${btoa(`${secretKey.trim()}:`)}`;
}

export function redactPaymongoSecrets(text: string): string {
  return text
    .replace(/\b(?:sk|pk)_(?:live|test)_[A-Za-z0-9*._-]+/gi, "[REDACTED_API_KEY]")
    .replace(/\bwhsk_[A-Za-z0-9*._-]+/gi, "[REDACTED_WEBHOOK_SECRET]")
    .replace(/\b(Basic|Bearer)\s+[A-Za-z0-9+/=._-]+/gi, "$1 [REDACTED]");
}

export type PaymongoSecretInspection = {
  present: boolean;
  trimmed: string;
  keyMode: "live" | "test" | "unknown";
  isPublishableKey: boolean;
  hasWrappingQuotes: boolean;
  hasWhitespaceMismatch: boolean;
  hasInternalWhitespace: boolean;
  formatIssue:
    | "missing"
    | "wrapping_quotes"
    | "internal_whitespace"
    | "publishable_key_used"
    | "unexpected_key_prefix"
    | null;
  length: number;
};

/**
 * Inspects PAYMONGO_SECRET_KEY formatting without ever exposing secret characters.
 */
export function inspectPaymongoSecret(
  rawSecret: string | null | undefined,
): PaymongoSecretInspection {
  const raw = rawSecret ?? "";
  const trimmed = raw.trim();
  const hasWhitespaceMismatch = raw.length > 0 && raw !== trimmed;
  if (!trimmed) {
    return {
      present: false,
      trimmed: "",
      keyMode: "unknown",
      isPublishableKey: false,
      hasWrappingQuotes: false,
      hasWhitespaceMismatch,
      hasInternalWhitespace: false,
      formatIssue: "missing",
      length: 0,
    };
  }
  const hasWrappingQuotes =
    (trimmed.startsWith('"') && trimmed.endsWith('"')) ||
    (trimmed.startsWith("'") && trimmed.endsWith("'")) ||
    trimmed.startsWith('"') ||
    trimmed.startsWith("'");
  const hasInternalWhitespace = /\s/.test(trimmed);
  const isPublishableKey =
    trimmed.startsWith("pk_live_") || trimmed.startsWith("pk_test_");
  const keyMode: "live" | "test" | "unknown" = trimmed.startsWith("sk_live_")
    ? "live"
    : trimmed.startsWith("sk_test_")
    ? "test"
    : "unknown";

  let formatIssue: PaymongoSecretInspection["formatIssue"] = null;
  if (hasWrappingQuotes) {
    formatIssue = "wrapping_quotes";
  } else if (hasInternalWhitespace) {
    formatIssue = "internal_whitespace";
  } else if (isPublishableKey) {
    formatIssue = "publishable_key_used";
  } else if (keyMode === "unknown") {
    formatIssue = "unexpected_key_prefix";
  }

  return {
    present: true,
    trimmed,
    keyMode,
    isPublishableKey,
    hasWrappingQuotes,
    hasWhitespaceMismatch,
    hasInternalWhitespace,
    formatIssue,
    length: trimmed.length,
  };
}

export type PaymongoCreateFailureClassification = {
  httpStatus: number;
  errorCode:
    | "payment_provider_auth_failed"
    | "paymongo_rejected"
    | "payment_provider_unavailable"
    | "payment_init_failed";
  buyerMessage: string;
  providerCode: string | null;
  providerDetail: string | null;
};

export function extractPaymongoErrorInfo(rawBody: string): {
  code: string | null;
  detail: string | null;
} {
  try {
    const parsed = JSON.parse(rawBody) as Record<string, unknown>;
    const errors = parsed?.errors;
    if (Array.isArray(errors) && errors.length > 0) {
      const first = asRecord(errors[0]);
      const rawCode = readString(first?.code);
      const rawDetail = readString(first?.detail);
      return {
        code: rawCode ? redactPaymongoSecrets(rawCode) : null,
        detail: rawDetail ? redactPaymongoSecrets(rawDetail) : null,
      };
    }
  } catch {
    // Non-JSON response body from upstream gateway.
  }
  return { code: null, detail: null };
}

export type PaymongoAuthDiagnostic = {
  diagnosis:
    | "key_revoked_or_not_found"
    | "key_valid_qrph_disabled"
    | "checkout_gateway_rejected_active_key"
    | "provider_auth_error"
    | "diagnostic_unreachable";
  capabilitiesStatus: number | null;
  capabilitiesCode: string | null;
  capabilitiesDetail: string | null;
  qrphEnabled: boolean | null;
  coreAuthStatus: number | null;
  coreAuthCode: string | null;
  coreAuthDetail: string | null;
};

type FetchLike = (input: string, init?: RequestInit) => Promise<Response>;

/**
 * When PayMongo's `/v2/checkout_sessions` gateway rejects a request with 401/403
 * (often masked behind `network_error: Received non-200 response: 404`),
 * runs a fast read-only probe against PayMongo's core API so server logs show
 * whether the key is revoked/missing (`api_key_not_found`), invalid, or active
 * with disabled QR Ph capability.
 */
export async function diagnosePaymongoAuthFailure(
  secretKey: string,
  opts?: { fetchImpl?: FetchLike; timeoutMs?: number },
): Promise<PaymongoAuthDiagnostic> {
  const doFetch = opts?.fetchImpl ?? fetch;
  const timeoutMs = opts?.timeoutMs ?? 4000;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);

  let capabilitiesStatus: number | null = null;
  let capabilitiesCode: string | null = null;
  let capabilitiesDetail: string | null = null;
  let qrphEnabled: boolean | null = null;
  let coreAuthStatus: number | null = null;
  let coreAuthCode: string | null = null;
  let coreAuthDetail: string | null = null;

  try {
    const capRes = await doFetch(
      "https://api.paymongo.com/v1/merchants/capabilities/payment_methods",
      {
        method: "GET",
        signal: controller.signal,
        headers: {
          Authorization: basicAuthHeader(secretKey),
          Accept: "application/json",
        },
      },
    );
    capabilitiesStatus = capRes.status;
    const capText = await capRes.text();
    if (capRes.ok) {
      try {
        const capJson = JSON.parse(capText) as unknown;
        const dataList: unknown[] = Array.isArray(capJson)
          ? capJson
          : Array.isArray((capJson as Record<string, unknown>)?.data)
          ? ((capJson as Record<string, unknown>).data as unknown[])
          : [];
        const types = new Set<string>();
        for (const entry of dataList) {
          if (typeof entry === "string") {
            const normalized = entry.trim().toLowerCase();
            if (normalized) types.add(normalized);
            continue;
          }
          const rec = asRecord(entry);
          const attrs = asRecord(rec?.attributes) ?? rec;
          const t = (readString(attrs?.type) ?? readString(rec?.id) ?? "")
            .toLowerCase();
          if (t) types.add(t);
        }
        qrphEnabled = types.has("qrph");
      } catch {
        qrphEnabled = null;
      }
      return {
        diagnosis: qrphEnabled === false
          ? "key_valid_qrph_disabled"
          : "checkout_gateway_rejected_active_key",
        capabilitiesStatus,
        capabilitiesCode: null,
        capabilitiesDetail: null,
        qrphEnabled,
        coreAuthStatus: null,
        coreAuthCode: null,
        coreAuthDetail: null,
      };
    }

    const capInfo = extractPaymongoErrorInfo(capText);
    capabilitiesCode = capInfo.code;
    capabilitiesDetail = capInfo.detail?.slice(0, 200) ?? null;

    if (capRes.status === 401 || capRes.status === 403) {
      const piRes = await doFetch(
        "https://api.paymongo.com/v1/payment_intents/pi_000000000000000000000000",
        {
          method: "GET",
          signal: controller.signal,
          headers: {
            Authorization: basicAuthHeader(secretKey),
            Accept: "application/json",
          },
        },
      );
      coreAuthStatus = piRes.status;
      const piText = await piRes.text();
      const piInfo = extractPaymongoErrorInfo(piText);
      coreAuthCode = piInfo.code;
      coreAuthDetail = piInfo.detail?.slice(0, 200) ?? null;
    }

    const lowerCore = (coreAuthCode ?? "").toLowerCase();
    const lowerCap = (capabilitiesCode ?? "").toLowerCase();
    const isRevokedOrMissing = lowerCore === "api_key_not_found" ||
      lowerCore === "authentication_invalid" ||
      lowerCap === "api_key_not_found" ||
      lowerCap === "authentication_invalid" ||
      lowerCap === "access_denied";

    return {
      diagnosis: isRevokedOrMissing
        ? "key_revoked_or_not_found"
        : "provider_auth_error",
      capabilitiesStatus,
      capabilitiesCode,
      capabilitiesDetail,
      qrphEnabled,
      coreAuthStatus,
      coreAuthCode,
      coreAuthDetail,
    };
  } catch {
    return {
      diagnosis: capabilitiesStatus == null
        ? "diagnostic_unreachable"
        : "provider_auth_error",
      capabilitiesStatus,
      capabilitiesCode,
      capabilitiesDetail,
      qrphEnabled,
      coreAuthStatus,
      coreAuthCode,
      coreAuthDetail,
    };
  } finally {
    clearTimeout(timer);
  }
}

/**
 * Classifies non-2xx responses from PayMongo Checkout Sessions API into safe
 * buyer-facing messages + machine-readable error codes without leaking secrets
 * or raw upstream payloads to clients.
 */
export function classifyPaymongoCreateSessionFailure(
  status: number,
  rawBody: string,
): PaymongoCreateFailureClassification {
  const { code: providerCode, detail: providerDetail } =
    extractPaymongoErrorInfo(rawBody);
  const lowerCode = (providerCode ?? "").toLowerCase();
  const lowerDetail = (providerDetail ?? "").toLowerCase();

  if (status === 401 || status === 403) {
    return {
      httpStatus: 503,
      errorCode: "payment_provider_auth_failed",
      buyerMessage:
        "Online payment is temporarily unavailable. Please try again later.",
      providerCode,
      providerDetail,
    };
  }

  if (status === 400 || status === 422) {
    if (
      lowerCode === "parameter_below_minimum" ||
      lowerDetail.includes("minimum")
    ) {
      return {
        httpStatus: 422,
        errorCode: "paymongo_rejected",
        buyerMessage:
          "This order total is below the minimum amount accepted for QR Ph payment.",
        providerCode,
        providerDetail,
      };
    }
    if (
      lowerDetail.includes("qrph") ||
      lowerDetail.includes("payment_method")
    ) {
      return {
        httpStatus: 422,
        errorCode: "paymongo_rejected",
        buyerMessage:
          "QR Ph payment is currently unavailable for this checkout. Please try again later.",
        providerCode,
        providerDetail,
      };
    }
    return {
      httpStatus: 422,
      errorCode: "paymongo_rejected",
      buyerMessage:
        "Your payment could not be accepted by the payment provider. Check your order details and try again.",
      providerCode,
      providerDetail,
    };
  }

  if (status === 429 || status >= 500) {
    return {
      httpStatus: 502,
      errorCode: "payment_provider_unavailable",
      buyerMessage:
        "The payment service is busy right now. Please try again in a moment.",
      providerCode,
      providerDetail,
    };
  }

  return {
    httpStatus: 502,
    errorCode: "payment_init_failed",
    buyerMessage:
      "We could not start your payment right now. Your order has not been charged—please try again.",
    providerCode,
    providerDetail,
  };
}

const PAYMONGO_CHECKOUT_V1_URL = "https://api.paymongo.com/v1/checkout_sessions";
const PAYMONGO_CHECKOUT_URL = "https://api.paymongo.com/v2/checkout_sessions";

/** Loads a checkout session from PayMongo before expiring or reconciling. */
export async function fetchPaymongoCheckoutSession(
  secretKey: string,
  sessionId: string,
  opts?: { fetchImpl?: FetchLike },
): Promise<CheckoutSessionOutcome | null> {
  const id = sessionId.trim();
  if (!id.startsWith("cs_")) return null;
  const doFetch = opts?.fetchImpl ?? fetch;
  const headers = {
    Authorization: basicAuthHeader(secretKey),
    Accept: "application/json",
  };

  // PayMongo Checkout V2 sessions are retrieved via /v1/checkout_sessions/{id}.
  for (const baseUrl of [PAYMONGO_CHECKOUT_V1_URL, PAYMONGO_CHECKOUT_URL]) {
    let response: Response;
    try {
      response = await doFetch(`${baseUrl}/${id}`, {
        method: "GET",
        headers,
      });
    } catch {
      return null;
    }
    if (response.status === 404) {
      await response.body?.cancel();
      continue;
    }
    if (!response.ok) {
      await response.body?.cancel();
      return null;
    }
    try {
      const payload = await response.json();
      return checkoutSessionOutcome(payload);
    } catch {
      return null;
    }
  }
  return null;
}

/**
 * Expires a prior PayMongo session only when it is safe (not paid / not in-flight
 * for a successful payment the app must keep tracking).
 */
export async function expirePaymongoCheckoutSessionIfSafe(
  secretKey: string,
  sessionId: string,
  opts?: { fetchImpl?: FetchLike },
): Promise<void> {
  const id = sessionId.trim();
  if (!id.startsWith("cs_")) return;
  const doFetch = opts?.fetchImpl ?? fetch;

  const current = await fetchPaymongoCheckoutSession(secretKey, id, opts);
  if (current?.outcome === "paid") {
    console.error(
      "skip expire: checkout session already paid",
      id.slice(0, 12),
    );
    return;
  }
  if (current?.outcome === "pending") {
    console.error(
      "skip expire: checkout session still pending payment",
      id.slice(0, 12),
    );
    return;
  }

  for (const baseUrl of [PAYMONGO_CHECKOUT_V1_URL, PAYMONGO_CHECKOUT_URL]) {
    try {
      const res = await doFetch(`${baseUrl}/${id}/expire`, {
        method: "POST",
        headers: {
          Authorization: basicAuthHeader(secretKey),
          Accept: "application/json",
        },
      });
      await res.body?.cancel();
      if (res.status === 404) continue;
      return;
    } catch {
      console.error("expire previous checkout session failed");
      return;
    }
  }
}
