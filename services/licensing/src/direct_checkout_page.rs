//! Small Paddle.js checkout page for the approved direct-checkout flow.

use crate::DirectServiceConfiguration;
use axum::response::Html;
use axum::routing::get;
use axum::Router;
use std::sync::Arc;

const PADDLE_JS_URL: &str = "https://cdn.paddle.com/paddle/v2/paddle.js";
const RETURN_SCHEME: &str = "superconnect://checkout?transactionId=";
const PRODUCT_SITE: &str = "https://superconnect.geminihe.org/";
const PRIVACY_URL: &str = "https://superconnect.geminihe.org/privacy/";
const TERMS_URL: &str = "https://superconnect.geminihe.org/terms/";
const REFUNDS_URL: &str = "https://superconnect.geminihe.org/refunds/";
const SUPPORT_EMAIL: &str = "support@superconnect.geminihe.org";

pub(crate) fn router(configuration: &DirectServiceConfiguration) -> Router {
    let checkout = Arc::new(render_checkout(configuration));
    let deletion = Arc::new(render_account_deletion());
    let root_checkout = checkout.clone();
    Router::new()
        .route(
            "/",
            get(move || {
                let page = root_checkout.clone();
                async move { Html((*page).clone()) }
            }),
        )
        .route(
            "/checkout",
            get(move || {
                let page = checkout.clone();
                async move { Html((*page).clone()) }
            }),
        )
        .route(
            "/account/delete",
            get(move || {
                let page = deletion.clone();
                async move { Html((*page).clone()) }
            }),
        )
}

fn render_checkout(configuration: &DirectServiceConfiguration) -> String {
    let supporter_price_id = html_attribute(&configuration.supporter_price_id);
    let all_device_price_id = html_attribute(&configuration.all_device_price_id);
    let paddle_client_token = javascript_string(&configuration.paddle_client_token);
    format!(
        r#"<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Superconnect checkout / 购买</title>
  <script src="{PADDLE_JS_URL}"></script>
</head>
<body>
  <main>
    <h1>Superconnect</h1>
    <p>一次性购买 / One-time purchase</p>
    <button type="button" data-price-id="{supporter_price_id}">
      ¥6 / CNY 6 — Supporter（一次性 / one-time）
    </button>
    <button type="button" data-price-id="{all_device_price_id}">
      ¥66 / CNY 66 — All-device（一次性 / one-time）
    </button>
    <p id="status" role="status" aria-live="polite">请选择方案 / Choose a plan.</p>
  </main>
  <footer>
    <p>
      <a href="{PRODUCT_SITE}">Superconnect 官网 / Product site</a>
      · <a href="{PRIVACY_URL}">隐私 / Privacy</a>
      · <a href="{TERMS_URL}">条款 / Terms</a>
      · <a href="{REFUNDS_URL}">退款 / Refunds</a>
    </p>
    <p>支持 / Support: <a href="mailto:{SUPPORT_EMAIL}">{SUPPORT_EMAIL}</a></p>
  </footer>
  <script>
    (function () {{
      var status = document.getElementById('status');
      function showStatus(message) {{ status.textContent = message; }}
      function openCheckout(priceId) {{
        if (!window.Paddle || !window.Paddle.Checkout) {{
          showStatus('支付暂不可用，请稍后重试。 / Checkout is temporarily unavailable.');
          return;
        }}
        showStatus('正在打开支付… / Opening checkout…');
        try {{
          window.Paddle.Checkout.open({{ items: [{{ priceId: priceId, quantity: 1 }}] }});
        }} catch (_) {{
          showStatus('无法打开支付，请稍后重试。 / Could not open checkout.');
        }}
      }}
      Array.prototype.forEach.call(document.querySelectorAll('[data-price-id]'), function (button) {{
        button.addEventListener('click', function () {{ openCheckout(button.dataset.priceId); }});
      }});
      if (!window.Paddle || typeof window.Paddle.Initialize !== 'function') {{
        showStatus('支付暂不可用，请稍后重试。 / Checkout is temporarily unavailable.');
        return;
      }}
      try {{
        window.Paddle.Initialize({{
          token: "{paddle_client_token}",
          eventCallback: function (event) {{
            if (!event || event.name !== 'checkout.completed' || !event.data) {{
              return;
            }}
            var transactionId = typeof event.data.transaction_id === 'string'
              ? event.data.transaction_id
              : '';
            if (!transactionId.startsWith('txn_')) {{
              showStatus('支付完成，但交易编号无效。 / Payment completed, but the transaction ID is invalid.');
              return;
            }}
            showStatus('支付完成，正在返回 Superconnect… / Payment complete. Returning…');
            window.location.href = '{RETURN_SCHEME}' + encodeURIComponent(transactionId);
          }}
        }});
      }} catch (_) {{
        showStatus('支付暂不可用，请稍后重试。 / Checkout is temporarily unavailable.');
      }}
    }}());
  </script>
</body>
</html>"#
    )
}

fn render_account_deletion() -> String {
    r#"<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>删除 Superconnect 账号 / Delete account</title>
</head>
<body>
  <main>
    <h1>删除账号与授权数据 / Delete account and licence data</h1>
    <p>这会删除 Superconnect 设备绑定并撤销授权。付款商店依法保留的交易与退款记录不会由此删除，也不会自动退款。</p>
    <p>This removes Superconnect device bindings and revokes licences. It does not erase records that a payment provider must retain or request a refund.</p>
    <label>邮箱 / Email <input id="email" type="email" autocomplete="email"></label>
    <button id="send" type="button">发送验证码 / Send code</button>
    <label>验证码 / Code <input id="code" inputmode="numeric" autocomplete="one-time-code" maxlength="6"></label>
    <label><input id="confirm" type="checkbox"> 我确认永久删除账号与设备授权 / I confirm permanent account and device-licence deletion.</label>
    <button id="delete" type="button">删除账号 / Delete account</button>
    <p id="status" role="status" aria-live="polite">请输入邮箱。 / Enter your email.</p>
  </main>
  <script>
    (function () {
      var requestId = '';
      var email = document.getElementById('email');
      var code = document.getElementById('code');
      var confirm = document.getElementById('confirm');
      var status = document.getElementById('status');
      function show(message) { status.textContent = message; }
      async function jsonPost(path, body, token) {
        var headers = { 'Content-Type': 'application/json' };
        if (token) { headers.Authorization = 'Bearer ' + token; }
        return fetch(path, { method: 'POST', headers: headers, body: JSON.stringify(body) });
      }
      document.getElementById('send').addEventListener('click', async function () {
        requestId = '';
        try {
          var response = await jsonPost('/v1/account/email/code', { email: email.value });
          var body = await response.json();
          if (!response.ok || typeof body.requestId !== 'string') { throw new Error(); }
          requestId = body.requestId;
          show('验证码已发送。 / Code sent.');
        } catch (_) { show('无法发送验证码。 / Could not send code.'); }
      });
      document.getElementById('delete').addEventListener('click', async function () {
        if (!requestId || !confirm.checked) {
          show('请先验证邮箱并确认删除。 / Verify your email and confirm deletion.');
          return;
        }
        try {
          var sessionResponse = await jsonPost('/v1/account/email/session', {
            requestId: requestId, code: code.value
          });
          var session = await sessionResponse.json();
          if (!sessionResponse.ok || typeof session.sessionToken !== 'string') { throw new Error(); }
          var deletion = await jsonPost('/v1/account/delete', { confirm: true }, session.sessionToken);
          if (deletion.status !== 204) { throw new Error(); }
          requestId = '';
          email.value = '';
          code.value = '';
          confirm.checked = false;
          show('账号与设备授权已删除。 / Account and device licences deleted.');
        } catch (_) { show('删除未完成，请稍后重试。 / Deletion did not complete; try again.'); }
      });
    }());
  </script>
</body>
</html>"#
        .to_owned()
}

fn html_attribute(value: &str) -> String {
    value
        .replace('&', "&amp;")
        .replace('"', "&quot;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}

fn javascript_string(value: &str) -> String {
    value
        .replace('\\', "\\\\")
        .replace('"', "\\\"")
        .replace('\r', "\\r")
        .replace('\n', "\\n")
}
