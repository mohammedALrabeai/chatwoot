# Routes a Zernio webhook payload to the correct WhatsApp (zernio) channel and processes it.
#
# Routing key: Zernio's internal account id in the payload is matched against the
# channel whose provider_config['account_id'] equals it — this keeps SaaS tenants isolated.
# TODO-VERIFY: exact account-id field in the webhook payload (assumed data.accountId).
class Webhooks::ZernioEventsJob < ApplicationJob
  queue_as :low

  def perform(params = {})
    channel = find_channel(params)
    return Rails.logger.warn('[ZERNIO] No matching channel for webhook payload') if channel.blank?
    return unless channel.account.active?

    case event_name(params)
    when 'message.received', *Whatsapp::IncomingMessageZernioService::STATUS_EVENTS
      # message.received builds inbound; the STATUS_EVENTS build a `statuses` payload.
      # Both are handled by the same service (it shapes params by event) and routed by
      # IncomingMessageBaseService#perform to process_messages / process_statuses.
      Whatsapp::IncomingMessageZernioService.new(inbox: channel.inbox, params: params).perform
    else
      Rails.logger.info("[ZERNIO] Ignoring event: #{event_name(params)}")
    end
  end

  private

  def event_name(params)
    params[:event] || params.dig(:data, :event)
  end

  def find_channel(params)
    # Zernio payload routes by the account block: account.accountId == account.id == our provider_config['account_id'].
    account_id = params.dig(:account, :accountId) || params.dig(:account, :id) || params[:accountId]
    return if account_id.blank?

    # Small scale: linear scan over zernio channels. Optimize with a JSONB query if this grows.
    Channel::Whatsapp.where(provider: 'zernio').find do |channel|
      channel.provider_config['account_id'].to_s == account_id.to_s
    end
  end
end
