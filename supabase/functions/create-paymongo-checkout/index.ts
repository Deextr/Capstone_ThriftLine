import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { corsHeaders, json } from "../_shared/cors.ts";
import {
  basicAuthHeader,
  classifyPaymongoCreateSessionFailure,
  diagnosePaymongoAuthFailure,
  expirePaymongoCheckoutSessionIfSafe,
  inspectPaymongoSecret,
  isPaymongoCheckoutUrl,
  redactPaymongoSecrets,
} from "../_shared/paymongo.ts";

const PAYMONGO_CHECKOUT_URL = "https://api.paymongo.com/v2/checkout_sessions";
const PAYMONGO_FETCH_TIMEOUT_MS = 20_000;
const QRPH_MIN_CENTAVOS = 100;

function readString(value: unknown): string {
  if (typeof value === "string") return value.trim();
  if (typeof value === "number" && Number.isFinite(value)) {
    return String(Math.trunc(value));
  }
  return "";
}

function readUuid(value: unknown): string {
  const raw = readString(value);
  return isUuid(raw) ? raw : "";
}

function readInt(value: unknown): number {
  if (typeof value === "number" && Number.isFinite(value)) {
    return Math.trunc(value);
  }
  if (typeof value === "string" && value.trim() !== "") {
    const parsed = Number(value.trim());
    if (Number.isFinite(parsed)) return Math.trunc(parsed);
  }
  return NaN;
}

function isUuid(value: string): boolean {
  return /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i
    .test(value);
}

const FN_NAME = "create-paymongo-checkout";

function logEvent(
  level: "error" | "log",
  fields: Record<string, unknown>,
): void {
  const line = JSON.stringify({ fn: FN_NAME, ...fields });
  if (level === "error") {
    console.error(line);
  } else {
    console.log(line);
  }
}

function errorResponse(
  status: number,
  errorCode: string,
  error: string,
): Response {
  return json(status, {
    success: false,
    error_code: errorCode,
    error,
  });
}

Deno.serve(async (req) => {
  const requestId = req.headers.get("x-request-id")?.trim() ||
    crypto.randomUUID();

  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  if (req.method !== "POST") {
    return errorResponse(405, "method_not_allowed", "Method not allowed");
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const secretInfo = inspectPaymongoSecret(Deno.env.get("PAYMONGO_SECRET_KEY"));
  if (!supabaseUrl || !anonKey || !serviceKey) {
    logEvent("error", {
      request_id: requestId,
      op: "env_validation",
      msg: "missing supabase env",
      error_code: "payment_init_failed",
    });
    return errorResponse(
      500,
      "payment_init_failed",
      "Payment service is temporarily unavailable. Please try again later.",
    );
  }
  if (!secretInfo.present || secretInfo.formatIssue !== null) {
    logEvent("error", {
      request_id: requestId,
      op: "secret_validation",
      msg: "invalid or missing PAYMONGO_SECRET_KEY",
      format_issue: secretInfo.formatIssue,
      key_mode: secretInfo.keyMode,
      key_length: secretInfo.length,
      has_wrapping_quotes: secretInfo.hasWrappingQuotes,
      has_whitespace_mismatch: secretInfo.hasWhitespaceMismatch,
      error_code: "payment_provider_auth_failed",
    });
    return errorResponse(
      503,
      "payment_provider_auth_failed",
      "Online payment is temporarily unavailable. Please try again later.",
    );
  }
  const paymongoSecret = secretInfo.trimmed;

  const authHeader = req.headers.get("Authorization") ?? "";
  if (!authHeader.toLowerCase().startsWith("bearer ")) {
    return errorResponse(401, "unauthenticated", "Please sign in to pay.");
  }

  let orderId = "";
  let channel = "";
  try {
    const body = await req.json();
    orderId = typeof body?.order_id === "string" ? body.order_id.trim() : "";
    const rawChannel = typeof body?.payment_method === "string"
      ? body.payment_method
      : typeof body?.channel === "string"
      ? body.channel
      : "";
    channel = rawChannel.trim().toLowerCase() || "qrph";
  } catch {
    return errorResponse(400, "invalid_checkout_info", "Order not found.");
  }
  if (!orderId || !isUuid(orderId)) {
    return errorResponse(400, "invalid_checkout_info", "Order not found.");
  }
  if (channel !== "qrph") {
    logEvent("error", {
      request_id: requestId,
      op: "request_validation",
      order_id: orderId,
      channel,
      error_code: "invalid_checkout_info",
      msg: "unsupported payment channel requested",
    });
    return errorResponse(400, "invalid_checkout_info", "Pay with QR Ph.");
  }

  const supabase = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: authHeader } },
    auth: { persistSession: false, autoRefreshToken: false },
  });

  const { data: userData, error: userError } = await supabase.auth.getUser();
  if (userError || !userData.user) {
    return errorResponse(401, "unauthenticated", "Please sign in to pay.");
  }
  const buyerId = userData.user.id;

  const service = createClient(supabaseUrl, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  let prepared = await supabase.rpc("prepare_paymongo_checkout", {
    p_order_id: orderId,
    p_channel: channel,
  });
  const firstPrep = (prepared.data ?? {}) as Record<string, unknown>;
  const firstPrepareOk = !prepared.error && firstPrep.success === true;
  if (!firstPrepareOk) {
    prepared = await service.rpc("prepare_paymongo_checkout", {
      p_order_id: orderId,
      p_channel: channel,
      p_buyer_id: buyerId,
    });
  }
  if (prepared.error) {
    logEvent("error", {
      request_id: requestId,
      op: "prepare_checkout",
      msg: "prepare_paymongo_checkout rpc error",
      order_id: orderId,
      code: prepared.error.code ?? null,
      detail: redactPaymongoSecrets(prepared.error.message ?? ""),
      error_code: "payment_init_failed",
    });
    return errorResponse(
      500,
      "payment_init_failed",
      "We could not prepare your payment right now. Please try again in a moment.",
    );
  }

  const prep = (prepared.data ?? {}) as Record<string, unknown>;
  if (prep.success === false) {
    const prepCode = readString(prep.error_code) || "invalid_checkout_info";
    const status = prepCode === "unauthenticated"
      ? 401
      : prepCode === "existing_payment_obligation"
      ? 409
      : 400;
    logEvent("error", {
      request_id: requestId,
      op: "prepare_checkout",
      msg: "prepare_paymongo_checkout rejected",
      order_id: orderId,
      error_code: prepCode,
      http_status: status,
    });
    return errorResponse(
      status,
      prepCode,
      String(
        prep.error ??
          "We could not prepare your payment right now. Please try again.",
      ),
    );
  }
  if (prep.already_paid === true) {
    return json(200, {
      success: true,
      already_paid: true,
      order_id: prep.order_id,
    });
  }
  if (prep.reuse === true && typeof prep.checkout_url === "string") {
    return json(200, {
      success: true,
      already_paid: false,
      checkout_url: prep.checkout_url,
      session_id: prep.session_id,
      payment_id: prep.payment_id,
    });
  }

  const amountCentavos = readInt(prep.amount_centavos);
  const paymentId = readUuid(prep.payment_id);
  const orderNumber = String(prep.order_number ?? "ThriftLine order");
  const orderCount = readInt(prep.order_count) || 1;
  if (!Number.isInteger(amountCentavos) || amountCentavos < 1 || !paymentId) {
    logEvent("error", {
      request_id: requestId,
      op: "validate_amount",
      msg: "prepare payload invalid",
      order_id: orderId,
      amount_centavos: prep.amount_centavos,
      payment_id: prep.payment_id,
      order_count: prep.order_count,
      error_code: "invalid_checkout_info",
    });
    return errorResponse(
      400,
      "invalid_checkout_info",
      "This order does not have a valid payable total.",
    );
  }
  if (amountCentavos < QRPH_MIN_CENTAVOS) {
    logEvent("error", {
      request_id: requestId,
      op: "validate_amount",
      msg: "amount below qrph minimum",
      order_id: orderId,
      payment_id: paymentId,
      amount_centavos: amountCentavos,
      error_code: "paymongo_rejected",
    });
    return errorResponse(
      422,
      "paymongo_rejected",
      "This order total is below the PHP 1.00 minimum for QR Ph payment.",
    );
  }

  const previousSession = typeof prep.previous_session_id === "string"
    ? prep.previous_session_id
    : "";

  const claimed = await service.rpc("claim_paymongo_checkout_session_init", {
    p_payment_id: paymentId,
    p_buyer_id: buyerId,
  });
  if (claimed.error) {
    logEvent("error", {
      request_id: requestId,
      op: "claim_init_lock",
      msg: "claim_paymongo_checkout_session_init rpc error",
      order_id: orderId,
      payment_id: paymentId,
      detail: redactPaymongoSecrets(claimed.error.message ?? ""),
      error_code: "payment_init_failed",
    });
    return errorResponse(
      500,
      "payment_init_failed",
      "We could not start your payment right now. Please try again in a moment.",
    );
  }
  const claimMap = (claimed.data ?? {}) as Record<string, unknown>;
  if (claimMap.already_paid === true) {
    await service.rpc("release_paymongo_checkout_session_init", {
      p_payment_id: paymentId,
    });
    return json(200, {
      success: true,
      already_paid: true,
      order_id: claimMap.order_id,
    });
  }
  if (claimMap.reuse === true && typeof claimMap.checkout_url === "string") {
    await service.rpc("release_paymongo_checkout_session_init", {
      p_payment_id: paymentId,
    });
    return json(200, {
      success: true,
      already_paid: false,
      checkout_url: claimMap.checkout_url,
      session_id: claimMap.session_id,
      payment_id: claimMap.payment_id,
    });
  }
  if (claimMap.claimed !== true) {
    const busyMessage = typeof claimMap.error === "string"
      ? claimMap.error
      : "Payment is already starting. Please wait a moment.";
    return errorResponse(409, "payment_already_starting", busyMessage);
  }

  // PayMongo v2 checkout_sessions only support success_url and cancel_url.
  // cancel_url is the hosted "return to merchant" link (no separate failed_url).
  const successUrl = Deno.env.get("PAYMONGO_SUCCESS_URL") ??
    `${supabaseUrl}/functions/v1/paymongo-return?status=success`;
  const cancelUrl = Deno.env.get("PAYMONGO_CANCEL_URL") ??
    `${supabaseUrl}/functions/v1/paymongo-return?status=cancel`;

  try {
    let paymongoRes: Response;
    const controller = new AbortController();
    const timeoutId = setTimeout(
      () => controller.abort(),
      PAYMONGO_FETCH_TIMEOUT_MS,
    );
    try {
      paymongoRes = await fetch(PAYMONGO_CHECKOUT_URL, {
        method: "POST",
        signal: controller.signal,
        headers: {
          Authorization: basicAuthHeader(paymongoSecret),
          "Content-Type": "application/json",
          Accept: "application/json",
        },
        body: JSON.stringify({
          data: {
            attributes: {
              description: orderCount > 1
                ? `ThriftLine checkout (${orderCount} shops)`
                : `ThriftLine ${orderNumber}`,
              line_items: [
                {
                  name: orderCount > 1
                    ? `ThriftLine checkout (${orderCount} shops)`
                    : orderNumber,
                  amount: amountCentavos,
                  currency: "PHP",
                  quantity: 1,
                },
              ],
              payment_method_types: [channel],
              send_email_receipt: false,
              show_description: true,
              show_line_items: true,
              reference_number: orderNumber.slice(0, 100),
              success_url:
                `${successUrl}${successUrl.includes("?") ? "&" : "?"}order_id=${orderId}`,
              cancel_url:
                `${cancelUrl}${cancelUrl.includes("?") ? "&" : "?"}order_id=${orderId}`,
              metadata: {
                order_id: orderId,
                payment_id: paymentId,
                paymongo_channel: channel,
                checkout_group_id: typeof prep.checkout_group_id === "string"
                  ? prep.checkout_group_id
                  : "",
                order_count: String(orderCount),
              },
            },
          },
        }),
      });
    } catch (err) {
      const timedOut = err instanceof DOMException && err.name === "AbortError";
      logEvent("error", {
        request_id: requestId,
        op: "paymongo_create_session",
        msg: timedOut
          ? "paymongo create session timed out"
          : "paymongo create session network error",
        order_id: orderId,
        payment_id: paymentId,
        key_mode: secretInfo.keyMode,
        timeout_ms: PAYMONGO_FETCH_TIMEOUT_MS,
        error_code: "payment_network_error",
      });
      return errorResponse(
        timedOut ? 504 : 502,
        "payment_network_error",
        timedOut
          ? "Payment took too long to connect. Please try again."
          : "Could not reach the payment service right now. Please try again.",
      );
    } finally {
      clearTimeout(timeoutId);
    }

    const paymongoText = await paymongoRes.text();
    let paymongoJson: Record<string, unknown> = {};
    try {
      paymongoJson = JSON.parse(paymongoText) as Record<string, unknown>;
    } catch {
      paymongoJson = {};
    }

    if (!paymongoRes.ok) {
      const classified = classifyPaymongoCreateSessionFailure(
        paymongoRes.status,
        paymongoText,
      );
      const authDiagnostic =
        paymongoRes.status === 401 || paymongoRes.status === 403
          ? await diagnosePaymongoAuthFailure(paymongoSecret)
          : null;
      logEvent("error", {
        request_id: requestId,
        op: "paymongo_create_session",
        msg: "paymongo create session failed",
        order_id: orderId,
        payment_id: paymentId,
        amount_centavos: amountCentavos,
        channel,
        key_mode: secretInfo.keyMode,
        key_length: secretInfo.length,
        has_whitespace_mismatch: secretInfo.hasWhitespaceMismatch,
        paymongo_status: paymongoRes.status,
        error_code: classified.errorCode,
        provider_code: classified.providerCode,
        provider_detail: classified.providerDetail?.slice(0, 300) ?? null,
        raw_preview: redactPaymongoSecrets(paymongoText).slice(0, 300),
        auth_diagnostic: authDiagnostic,
      });
      return errorResponse(
        classified.httpStatus,
        classified.errorCode,
        classified.buyerMessage,
      );
    }

    const data = (paymongoJson.data ?? {}) as Record<string, unknown>;
    const attributes = (data.attributes ?? {}) as Record<string, unknown>;
    const sessionId = typeof data.id === "string" ? data.id : "";
    const checkoutUrl =
      typeof attributes.checkout_url === "string" ? attributes.checkout_url : "";
    if (!sessionId.startsWith("cs_") || !isPaymongoCheckoutUrl(checkoutUrl)) {
      logEvent("error", {
        request_id: requestId,
        op: "paymongo_create_session",
        msg: "paymongo create session invalid response shape",
        order_id: orderId,
        payment_id: paymentId,
        key_mode: secretInfo.keyMode,
        has_cs_prefix: sessionId.startsWith("cs_"),
        has_valid_url: isPaymongoCheckoutUrl(checkoutUrl),
        error_code: "payment_init_failed",
      });
      return errorResponse(
        502,
        "payment_init_failed",
        "We could not start your payment right now. Your order has not been charged—please try again.",
      );
    }

    const attached = await service.rpc("attach_paymongo_checkout", {
      p_payment_id: paymentId,
      p_session_id: sessionId,
      p_checkout_url: checkoutUrl,
      p_buyer_id: buyerId,
    });
    if (attached.error) {
      logEvent("error", {
        request_id: requestId,
        op: "attach_session",
        msg: "attach_paymongo_checkout rpc error",
        order_id: orderId,
        payment_id: paymentId,
        code: attached.error.code ?? null,
        detail: redactPaymongoSecrets(attached.error.message ?? ""),
        error_code: "payment_init_failed",
      });
      return errorResponse(
        500,
        "payment_init_failed",
        "We could not save your payment session. Your order has not been charged—please try again.",
      );
    }
    const attachMap = (attached.data ?? {}) as Record<string, unknown>;
    if (attachMap.success === false) {
      const attachCode = readString(attachMap.error_code) || "payment_init_failed";
      logEvent("error", {
        request_id: requestId,
        op: "attach_session",
        msg: "attach_paymongo_checkout rejected",
        order_id: orderId,
        payment_id: paymentId,
        error_code: attachCode,
      });
      return errorResponse(
        attachCode === "checkout_session_expired" ? 400 : 500,
        attachCode,
        String(
          attachMap.error ??
            "We could not save your payment session. Please try again.",
        ),
      );
    }
    if (attachMap.already_paid === true) {
      return json(200, {
        success: true,
        already_paid: true,
        order_id: attachMap.order_id,
      });
    }

    if (previousSession && previousSession !== sessionId) {
      await expirePaymongoCheckoutSessionIfSafe(
        paymongoSecret,
        previousSession,
      );
    }

    return json(200, {
      success: true,
      already_paid: false,
      checkout_url: checkoutUrl,
      session_id: sessionId,
      payment_id: paymentId,
    });
  } finally {
    await service.rpc("release_paymongo_checkout_session_init", {
      p_payment_id: paymentId,
    });
  }
});
