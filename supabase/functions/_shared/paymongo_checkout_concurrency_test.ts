import {
  checkoutSessionOutcome,
  classifyPaymongoCreateSessionFailure,
  diagnosePaymongoAuthFailure,
  expirePaymongoCheckoutSessionIfSafe,
  inspectPaymongoSecret,
  redactPaymongoSecrets,
} from "./paymongo.ts";

Deno.test("classifies PayMongo 401 invalid-key network_error 404 as provider auth failure", () => {
  const res = classifyPaymongoCreateSessionFailure(
    401,
    JSON.stringify({
      errors: [
        { code: "network_error", detail: "Received non-200 response: 404" },
      ],
    }),
  );
  if (res.errorCode !== "payment_provider_auth_failed" || res.httpStatus !== 503) {
    throw new Error(`unexpected classification: ${JSON.stringify(res)}`);
  }
});

Deno.test("classifies PayMongo minimum amount 400 rejection distinctly", () => {
  const res = classifyPaymongoCreateSessionFailure(
    400,
    JSON.stringify({
      errors: [
        {
          code: "parameter_below_minimum",
          detail: "The minimum value for the amount is 100.",
        },
      ],
    }),
  );
  if (res.errorCode !== "paymongo_rejected" || res.httpStatus !== 422) {
    throw new Error(`unexpected classification: ${JSON.stringify(res)}`);
  }
  if (!res.buyerMessage.toLowerCase().includes("minimum")) {
    throw new Error(`expected minimum guidance, got ${res.buyerMessage}`);
  }
});

Deno.test("classifies PayMongo 5xx/429 as temporary provider unavailability", () => {
  for (const status of [429, 502, 503]) {
    const res = classifyPaymongoCreateSessionFailure(status, "upstream error");
    if (res.errorCode !== "payment_provider_unavailable") {
      throw new Error(`status ${status} misclassified: ${JSON.stringify(res)}`);
    }
  }
});

Deno.test("paid checkout session outcome is never treated as expired", () => {
  const outcome = checkoutSessionOutcome({
    data: {
      id: "cs_test_paid",
      attributes: {
        status: "active",
        payments: [
          {
            data: {
              id: "pay_test",
              attributes: { status: "paid", amount: 1000, currency: "PHP" },
            },
          },
        ],
      },
    },
  });
  if (outcome.outcome !== "paid") {
    throw new Error(`expected paid, got ${outcome.outcome}`);
  }
});

Deno.test("pending checkout session stays pending", () => {
  const outcome = checkoutSessionOutcome({
    data: {
      id: "cs_test_pending",
      attributes: {
        status: "active",
        payments: [
          {
            data: {
              id: "pay_test",
              attributes: {
                status: "awaiting_payment_method",
                amount: 1000,
                currency: "PHP",
              },
            },
          },
        ],
      },
    },
  });
  if (outcome.outcome !== "pending") {
    throw new Error(`expected pending, got ${outcome.outcome}`);
  }
});

Deno.test("inspectPaymongoSecret detects publishable keys, quotes, whitespace, and key mode", () => {
  const pub = inspectPaymongoSecret("pk_live_123456");
  if (pub.formatIssue !== "publishable_key_used") {
    throw new Error(`expected publishable_key_used, got ${pub.formatIssue}`);
  }
  const quoted = inspectPaymongoSecret('"sk_live_123456"');
  if (quoted.formatIssue !== "wrapping_quotes") {
    throw new Error(`expected wrapping_quotes, got ${quoted.formatIssue}`);
  }
  const live = inspectPaymongoSecret("  sk_live_abcdef  ");
  if (live.formatIssue !== null || live.keyMode !== "live" || !live.hasWhitespaceMismatch) {
    throw new Error(`unexpected live inspection: ${JSON.stringify(live)}`);
  }
});

Deno.test("redactPaymongoSecrets strips secret keys and auth headers from diagnostic text", () => {
  const raw =
    'API key sk_live_abc123**** Basic dGVzdDo= failed with pk_test_xyz';
  const cleaned = redactPaymongoSecrets(raw);
  if (
    cleaned.includes("sk_live_") ||
    cleaned.includes("pk_test_") ||
    cleaned.includes("dGVzdDo=")
  ) {
    throw new Error(`secret was not redacted: ${cleaned}`);
  }
});

Deno.test("diagnosePaymongoAuthFailure distinguishes revoked keys vs disabled qrph capability", async () => {
  const revoked = await diagnosePaymongoAuthFailure("sk_live_dummy", {
    fetchImpl: async (url) => {
      if (url.includes("/capabilities/")) {
        return new Response(
          JSON.stringify({
            errors: [{ code: "access_denied", detail: "API key is invalid." }],
          }),
          { status: 401 },
        );
      }
      return new Response(
        JSON.stringify({
          errors: [
            {
              code: "api_key_not_found",
              detail: "API key sk_live_dum**** does not exist.",
            },
          ],
        }),
        { status: 401 },
      );
    },
  });
  if (revoked.diagnosis !== "key_revoked_or_not_found") {
    throw new Error(`expected key_revoked_or_not_found, got ${JSON.stringify(revoked)}`);
  }

  const noQrph = await diagnosePaymongoAuthFailure("sk_test_dummy", {
    fetchImpl: async () =>
      new Response(
        JSON.stringify(["card", "gcash"]),
        { status: 200 },
      ),
  });
  if (noQrph.diagnosis !== "key_valid_qrph_disabled" || noQrph.qrphEnabled !== false) {
    throw new Error(`expected key_valid_qrph_disabled, got ${JSON.stringify(noQrph)}`);
  }

  const withQrph = await diagnosePaymongoAuthFailure("sk_live_dummy", {
    fetchImpl: async () =>
      new Response(
        JSON.stringify(["gcash", "paymaya", "qrph"]),
        { status: 200 },
      ),
  });
  if (
    withQrph.diagnosis !== "checkout_gateway_rejected_active_key" ||
    withQrph.qrphEnabled !== true
  ) {
    throw new Error(`expected active key with qrph enabled, got ${JSON.stringify(withQrph)}`);
  }
});

Deno.test("expirePaymongoCheckoutSessionIfSafe retrieves and expires via v1 checkout_sessions", async () => {
  const calls: string[] = [];
  await expirePaymongoCheckoutSessionIfSafe("sk_live_dummy", "cs_test_123", {
    fetchImpl: async (url, init) => {
      calls.push(`${init?.method ?? "GET"} ${url}`);
      if (url.endsWith("/expire")) {
        return new Response("{}", { status: 200 });
      }
      return new Response(
        JSON.stringify({
          data: {
            id: "cs_test_123",
            attributes: { status: "active", payments: [] },
          },
        }),
        { status: 200 },
      );
    },
  });
  if (
    calls.length !== 2 ||
    calls[0] !== "GET https://api.paymongo.com/v1/checkout_sessions/cs_test_123" ||
    calls[1] !== "POST https://api.paymongo.com/v1/checkout_sessions/cs_test_123/expire"
  ) {
    throw new Error(`unexpected fetch sequence: ${JSON.stringify(calls)}`);
  }
});
