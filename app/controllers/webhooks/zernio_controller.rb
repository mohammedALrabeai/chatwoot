# Receives Zernio webhooks (inbound messages, delivery/read status) and enqueues them.
#
# Zernio signs webhooks with HMAC-SHA256 over the raw body. The webhook is configured
# once per Zernio account (no inbox in the URL), so verification uses an optional global
# secret (ENV['ZERNIO_WEBHOOK_SECRET']). If unset, payloads are accepted — set it in
# production. TODO-VERIFY: exact signature header name against Zernio docs/@zernio/node.
class Webhooks::ZernioController < ActionController::API
  def process_payload
    return head :unauthorized unless valid_signature?

    Webhooks::ZernioEventsJob.perform_later(params.to_unsafe_hash)
    head :ok
  end

  private

  def valid_signature?
    secret = ENV['ZERNIO_WEBHOOK_SECRET'].presence
    return true if secret.blank?

    signature = request.headers['X-Zernio-Signature'].to_s.delete_prefix('sha256=')
    expected = OpenSSL::HMAC.hexdigest('SHA256', secret, request.raw_post)
    ActiveSupport::SecurityUtils.secure_compare(signature, expected)
  end
end
