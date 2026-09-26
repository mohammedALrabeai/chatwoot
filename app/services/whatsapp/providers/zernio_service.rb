# Zernio WhatsApp provider (https://zernio.com) — an official layer over the Meta WhatsApp Cloud API.
#
# SaaS isolation: credentials are PER-INBOX, stored in provider_config:
#   api_key    -> Zernio API key (sent as "Authorization: Bearer <key>")
#   account_id -> Zernio's INTERNAL account id (accounts[]._id from GET /accounts).
#                 NOTE: this is NOT the Meta wabaId. Passing the wabaId returns
#                 "Invalid accountId format".
#
# Zernio's template component format matches Meta's, so template_info[:parameters]
# (already built in Meta component shape by Chatwoot) is forwarded unchanged.
#
# Confirmed endpoints (2026-09-06 live test):
#   GET  /accounts
#   GET  /whatsapp/templates?accountId=<_id>   -> { success, templates: [...] }
#   POST /inbox/conversations                  -> send/create by participant
#
# Items marked TODO-VERIFY should be confirmed against @zernio/node or a live send
# before production rollout (exact field names for text send and outbound message id).
class Whatsapp::Providers::ZernioService < Whatsapp::Providers::BaseService
  def send_message(phone_number, message)
    if message.attachments.present?
      send_attachment_message(phone_number, message)
    else
      send_text_message(phone_number, message)
    end
  end

  def send_template(phone_number, template_info, message)
    body = {
      accountId: account_id,
      participantId: normalize_recipient(phone_number),
      templateName: template_info[:name],
      templateLanguage: template_info[:lang_code],
      # Zernio uses Meta's component format; template_info[:parameters] is already in that shape.
      components: template_info[:parameters] || []
    }
    process_zernio_response(post('/inbox/conversations', body), message)
  end

  def sync_templates
    whatsapp_channel.mark_message_templates_updated
    templates = fetch_templates
    return if templates.blank?

    whatsapp_channel.account.update_cache_key('inbox') if templates != whatsapp_channel.message_templates
    # rubocop:disable Rails/SkipsModelValidations
    whatsapp_channel.update_columns(message_templates: templates, message_templates_last_updated: Time.current)
    # rubocop:enable Rails/SkipsModelValidations
  end

  def validate_provider_config?
    response = HTTParty.get("#{api_base_path}/accounts", headers: api_headers)
    response.success?
  end

  def api_headers
    { 'Authorization' => "Bearer #{whatsapp_channel.provider_config['api_key']}", 'Content-Type' => 'application/json' }
  end

  # TODO-VERIFY: exact media path against @zernio/node.
  def media_url(media_id)
    "#{api_base_path}/media/#{media_id}"
  end

  def error_message(response)
    parsed = response.parsed_response
    return "HTTP #{response.code}" unless parsed.is_a?(Hash)

    parsed['error'] || parsed['message'] || "HTTP #{response.code}"
  end

  private

  def account_id
    whatsapp_channel.provider_config['account_id']
  end

  def api_base_path
    ENV.fetch('ZERNIO_API_BASE_URL', 'https://zernio.com/api/v1')
  end

  # Zernio expects E.164 without the leading "+".
  def normalize_recipient(phone_number)
    phone_number.to_s.delete_prefix('+')
  end

  def post(path, body)
    HTTParty.post("#{api_base_path}#{path}", headers: api_headers, body: body.to_json)
  end

  # Zernio conversation id stored on the Chatwoot conversation by IncomingMessageZernioService.
  # Present => there is an open 24h window, so we reply into it (free-form allowed).
  def zernio_conversation_id(message)
    message.conversation&.additional_attributes&.dig('zernio_conversation_id')
  end

  def send_text_message(phone_number, message)
    conv_id = zernio_conversation_id(message)
    response = if conv_id.present?
                 # Reply within the open window: message is a plain STRING (confirmed live).
                 post("/inbox/conversations/#{conv_id}/messages", { accountId: account_id, message: message.outgoing_content })
               else
                 # No open Zernio conversation (business-initiated) — WhatsApp requires a template here.
                 post('/inbox/conversations', { accountId: account_id, participantId: normalize_recipient(phone_number), message: message.outgoing_content })
               end
    process_zernio_response(response, message)
  end

  def send_attachment_message(phone_number, message)
    attachment = message.attachments.first
    conv_id = zernio_conversation_id(message)
    response = if conv_id.present?
                 post("/inbox/conversations/#{conv_id}/messages",
                      { accountId: account_id, message: message.outgoing_content.to_s, attachmentUrl: attachment.download_url })
               else
                 post('/inbox/conversations',
                      { accountId: account_id, participantId: normalize_recipient(phone_number),
                        message: message.outgoing_content.to_s, attachmentUrl: attachment.download_url })
               end
    process_zernio_response(response, message)
  end

  # Zernio responses are not in Meta's shape; extract the outbound message id.
  def process_zernio_response(response, message)
    parsed = response.parsed_response
    if response.success? && parsed.is_a?(Hash) && parsed['success'] != false
      parsed.dig('data', 'messageId') || parsed.dig('data', 'id') || parsed['messageId']
    else
      handle_zernio_error(response, message)
      nil
    end
  end

  def handle_zernio_error(response, message)
    Rails.logger.error("[ZERNIO] send failed: #{response.code} #{response.body}")
    return if message.blank?

    message.external_error = error_message(response)
    message.status = :failed
    message.save!
  end

  def fetch_templates
    response = HTTParty.get("#{api_base_path}/whatsapp/templates", headers: api_headers, query: { accountId: account_id })
    return [] unless response.success?

    Array(response.parsed_response['templates']).map { |template| normalize_template(template) }
  end

  # Map a Zernio template object into the message_templates shape Chatwoot's UI expects.
  def normalize_template(template)
    {
      'id' => template['id'],
      'name' => template['name'],
      'status' => template['status'].to_s.downcase,
      'category' => template['category'].to_s.downcase,
      'language' => template['language'],
      'components' => template['components']
    }
  end
end

Whatsapp::Providers::ZernioService.prepend_mod_with('Whatsapp::Providers::ZernioService')
