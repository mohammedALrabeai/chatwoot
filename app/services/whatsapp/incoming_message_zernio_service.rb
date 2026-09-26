# Handles inbound Zernio webhooks (`message.received`).
#
# Strategy: translate Zernio's payload into the Meta-shaped `processed_params` that
# Whatsapp::IncomingMessageBaseService already understands, so ALL downstream logic
# (contact / conversation / message creation, dedup, locking) is reused unchanged.
#
# v1 handles TEXT inbound. Media / interactive / location inbound is a TODO once the
# exact Zernio media webhook payload is confirmed.
class Whatsapp::IncomingMessageZernioService < Whatsapp::IncomingMessageBaseService
  private

  def processed_params
    @processed_params ||= build_meta_shaped_params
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
      messages: [
        {
          id: msg_id,
          from: phone,
          timestamp: message[:sentAt],
          type: 'text',
          text: { body: message[:text].to_s }
        }
      ],
      contacts: [
        { wa_id: phone, profile: { name: sender[:name].presence || phone } }
      ]
    }
  end

  # TODO-VERIFY: Zernio media download flow. Returning nil skips attachment download for now.
  def download_attachment_file(_attachment_payload)
    nil
  end
end
