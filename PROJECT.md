# GitWish

- **品牌**：Wishworks
- **官网**：https://wishworks.dev/gitwish
- **Bundle ID**：`dev.wishworks.gitwish`
- **CLI 命令**：`gitwish`（SwiftPM product：`gitwish-cli`，打包后位于 `GitWish.app/Contents/Helpers/gitwish`）
- **URL Scheme**：`gitwish://`
- **Dodo Payments Product ID（占位）**：`pdt_gitwish_placeholder`

---

## 七、收款与 License 约束（Jun 2026-12-29 定，所有 Agent 必须遵守）

**唯一支付渠道：Dodo Payments（Merchant of Record）。** 不再接入、不保留 Gumroad / PayPal / 面包多 / Lemon Squeezy / Paddle / Stripe 等任何其他支付或结算方式；已有相关代码或配置一律移除，不要新增。

- 账户：`https://app.dodopayments.com`，Jun 以个人身份注册（China，已在其官方支持名单）。
- 接入一律走 **Checkout Sessions**（`POST /checkouts`）；`POST /payments`、`POST /subscriptions` 已废弃，不要用。
- 一次性买断用 Checkout 的一次性付款；若做订阅，区分 `subscription_period_*`（到期）与 `payment_frequency_*`（扣款周期），长期订阅 period 设 20 年。
- **License 校验走 Dodo 的公开端点**，App 内不要带任何 API key：`POST /licenses/activate`、`/licenses/validate`、`/licenses/deactivate`（test: `https://test.dodopayments.com`，live: `https://live.dodopayments.com`）。激活后保存返回的实例 ID（`lki_...`）用于解绑。
- Webhook 必须按 Standard Webhooks 规范验签，密钥只放服务端，永不进仓库。
- 开发只用 test mode key；live key 由 Jun 本人在后台生成并保管。
- 文档：`https://docs.dodopayments.com`（每页 URL 加 `.md` 取 Markdown，索引 `https://docs.dodopayments.com/llms.txt`）；MCP 文档服务器 `https://knowledge.dodopayments.com/mcp`。
- 卖点：国内 founding ¥16（限量 50，正式 ¥29）、海外 $15。
