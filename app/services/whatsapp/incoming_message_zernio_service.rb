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

  def build_meta_shaped_params
    data = params[:data] || {}
    sender = data[:sender] || {}
    phone = sender[:phoneNumber].to_s.delete_prefix('+')

    {
      messages: [
        {
          id: data[:messageId],
          from: phone,
          timestamp: data[:timestamp],
          type: 'text',
          text: { body: data[:text].to_s }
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
