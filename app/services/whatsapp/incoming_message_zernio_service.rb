# Handles inbound Zernio webhooks (`message.received`).
#
# Strategy: translate Zernio's payload into the Meta-shaped `processed_params` that
# Whatsapp::IncomingMessageBaseService already understands, so ALL downstream logic
# (contact / conversation / message creation, dedup, locking) is reused unchanged.
#
# Handles TEXT and MEDIA inbound (image / video / audio / sticker / document). Media is
# mapped to the Meta media shape so the base service's attach_files path reuses unchanged;
# the bytes are fetched from Zernio's authenticated media endpoint on webhook arrival.
class Whatsapp::IncomingMessageZernioService < Whatsapp::IncomingMessageBaseService
  # Zernio delivery-status events -> Chatwoot message status enum. Handled here (not just
  # message.received) so a template/message that Meta rejects AFTER Zernio returns 200 is
  # marked "failed" with its error, instead of staying "sent". 'sent' is intentionally
  # omitted: Chatwoot already marks outbound messages sent on send, and re-applying it
  # could downgrade an out-of-order 'delivered'/'read' that arrived first.
  STATUS_EVENTS = %w[message.delivered message.read message.failed].freeze

  # Zernio inbound attachment `type` -> the Meta-style message `type` that
  # IncomingMessageBaseService#attach_files + file_content_type understand.
  ZERNIO_ATTACHMENT_TYPES = {
    'image' => 'image', 'sticker' => 'image',
    'video' => 'video',
    'audio' => 'audio', 'voice' => 'audio',
    'file' => 'document', 'document' => 'document'
  }.freeze

  private

  def processed_params
    @processed_params ||= status_event? ? build_status_params : build_meta_shaped_params
  end

  def event_name
    (params[:event].presence || params.dig(:data, :event)).to_s
  end

  def status_event?
    STATUS_EVENTS.include?(event_name)
  end

  # Map a Zernio status webhook (WebhookPayloadMessageDeliveryStatus) into the Meta-shaped
  # `statuses` array that IncomingMessageBaseService#process_statuses already understands.
  # Match key: message.platformMessageId == the wamid we stored as the outbound source_id.
  def build_status_params
    message = params[:message] || {}
    source_id = message[:platformMessageId].presence || message[:id]
    status = event_name.split('.').last # delivered | read | failed

    entry = { id: source_id, status: status, timestamp: params[:statusAt].presence || message[:sentAt] }
    entry[:errors] = zernio_status_errors if status == 'failed'
    { statuses: [entry] }
  end

  # Zernio error object: { code (int), message, details, ... } -> Meta shape [{ code, title }]
  # that update_message_with_status renders into message.external_error.
  def zernio_status_errors
    error = params[:error]
    return [] if error.blank?

    [{ code: error[:code], title: error[:message].presence || error[:details].presence || 'Unknown error' }]
  end

  # Persist Zernio's conversation id on the Chatwoot conversation so outbound replies
  # can target POST /inbox/conversations/{id}/messages (free-form within the 24h window)
  # instead of the create-conversation endpoint (which requires a template).
  def set_conversation
    super
    zernio_conversation_id = params.dig(:message, :conversationId)
    return if zernio_conversation_id.blank? || @conversation.blank?
    return if @conversation.additional_attributes['zernio_conversation_id'] == zernio_conversation_id

    @conversation.update!(
      additional_attributes: @conversation.additional_attributes.merge('zernio_conversation_id' => zernio_conversation_id)
    )
  end

  def build_meta_shaped_params
    # Zernio `message.received` payload: fields live under `message` (not `data`).
    message = params[:message] || {}
    sender = message[:sender] || {}
    # WhatsApp: sender.phoneNumber is E.164 with '+'; sender.id is the phone without '+'
    # (or a Business-Scoped User ID for username-only users).
    phone = (sender[:phoneNumber].presence || sender[:id]).to_s.delete_prefix('+')
    msg_id = message[:platformMessageId].presence || message[:id]

    {
      messages: [inbound_message(message, msg_id, phone)],
      contacts: [{ wa_id: phone, profile: { name: sender[:name].presence || phone } }]
    }
  end

  # One Meta-shaped inbound message. A media message carries a sub-hash (keyed by the
  # resolved type, e.g. :image) holding Zernio's authenticated media `url` for
  # download_attachment_file to fetch; the caption (Zernio `text`) becomes the body.
  def inbound_message(message, msg_id, phone)
    base = { id: msg_id, from: phone, timestamp: message[:sentAt] }
    attachment = Array(message[:attachments]).find { |a| a[:url].present? }

    return base.merge(type: 'text', text: { body: message[:text].to_s }) if attachment.blank?

    type = ZERNIO_ATTACHMENT_TYPES[attachment[:type].to_s] || 'document'
    base.merge(
      type: type,
      type.to_sym => { url: attachment[:url], mime_type: attachment[:mimeType], caption: message[:text].presence }.compact
    )
  end

  # Zernio's WhatsApp media `url` is an AUTHENTICATED endpoint (GET /whatsapp/media/{id});
  # it must be fetched with the Bearer key (fetching without it returns 401). Meta drops
  # inbound media after a short retention window, so we download the bytes now (on webhook)
  # and let Chatwoot store them. Returning nil just skips the attachment (message still saved).
  def download_attachment_file(attachment_payload)
    url = attachment_payload[:url]
    return if url.blank?

    url = "#{zernio_api_base}/#{url.to_s.delete_prefix('/')}" unless url.to_s.start_with?('http')
    Down.download(url, headers: inbox.channel.api_headers)
  rescue Down::Error => e
    Rails.logger.error("[ZERNIO] media download failed (#{url}): #{e.message}")
    nil
  end

  def zernio_api_base
    ENV.fetch('ZERNIO_API_BASE_URL', 'https://zernio.com/api/v1')
  end
end
