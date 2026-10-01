# Zernio WhatsApp provider (https://zernio.com) — an official layer over the Meta WhatsApp Cloud API.
#
# SaaS isolation: credentials are PER-INBOX, stored in provider_config:
#   api_key    -> Zernio API key (sent as "Authorization: Bearer <key>")
#   account_id -> Zernio's INTERNAL account id (accounts[]._id from GET /accounts).
#                 NOTE: this is NOT the Meta wabaId. Passing the wabaId returns
#                 "Invalid accountId format".
#
# Template variables: Zernio does NOT accept Meta's "components" array. It wants a FLAT
# string array `templateParams` (text-header vars, then body vars, then one value per
# dynamic URL button), plus `templateButtonParams` (copy_code/flow) and `headerMedia`
# (media header). send_template flattens Chatwoot's Meta components into that shape.
# Sending `components` instead makes Zernio forward ZERO vars to Meta -> error 132000
# "Template parameter count mismatch" (root cause fixed 2026-09-30, verified live).
#
# Confirmed endpoints (live tests 2026-09-06, template send 2026-09-30):
#   GET  /accounts
#   GET  /whatsapp/templates?accountId=<_id>                       -> { success, templates: [...] }
#   POST /inbox/conversations {templateName,templateParams:[...]}  -> business-initiated template
#   POST /inbox/conversations/{id}/messages {message}             -> free-form reply in 24h window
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
      templateLanguage: template_info[:lang_code]
    }.merge(zernio_template_parameters(template_info[:parameters]))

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

  # Chatwoot builds template variables as a Meta-style "components" array (header/body/
  # button components, each with typed parameters). Zernio's API does NOT accept Meta
  # components; it wants a FLAT string array `templateParams` in slot order (text-header
  # vars, then body vars, then one value per dynamic URL button), with `templateButtonParams`
  # for copy_code/flow buttons and `headerMedia` for a media header. Returns only the keys
  # that apply, to be merged into the create-conversation body.
  def zernio_template_parameters(components)
    components = Array(components).map { |component| component.to_h.with_indifferent_access }
    flat = []
    url_buttons = []
    button_params = []
    header_media = nil

    components.each do |component|
      case component[:type].to_s
      when 'header'
        Array(component[:parameters]).each do |param|
          if param[:type].to_s == 'text'
            flat << parameter_value(param)
          else
            header_media ||= header_media_value(param)
          end
        end
      when 'body'
        Array(component[:parameters]).each { |param| flat << parameter_value(param) }
      when 'button'
        collect_button_parameter(component, url_buttons, button_params)
      end
    end

    # Dynamic URL button values follow header+body, ordered by the button's template index.
    flat.concat(url_buttons.sort_by(&:first).map(&:last))

    payload = {}
    payload[:templateParams] = flat if flat.present?
    payload[:templateButtonParams] = button_params if button_params.present?
    payload[:headerMedia] = header_media if header_media.present?
    payload
  end

  def parameter_value(param)
    case param[:type].to_s
    when 'currency' then param.dig(:currency, :fallback_value).to_s
    when 'date_time' then param.dig(:date_time, :fallback_value).to_s
    else param[:text].to_s
    end
  end

  def header_media_value(param)
    media = param[param[:type].to_s]
    link = media.is_a?(Hash) ? media[:link] : nil
    link.present? ? { link: link } : nil
  end

  # Dynamic URL buttons contribute a value to the flat templateParams (ordered by index);
  # copy_code/flow buttons are addressed by index in templateButtonParams instead.
  def collect_button_parameter(component, url_buttons, button_params)
    index = component[:index].to_i
    param = Array(component[:parameters]).first || {}
    if param[:type].to_s == 'coupon_code'
      button_params << { index: index, subType: 'copy_code', value: param[:coupon_code].to_s }
    else
      url_buttons << [index, param[:text].to_s]
    end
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
    # attachmentType MUST be set, else Zernio defaults to "file" and an image/video arrives
    # as a generic document. attachmentUrl must be publicly fetchable by Zernio (Chatwoot's
    # signed blob URL on our public host). Caption (if any) rides along in `message`.
    body = {
      accountId: account_id,
      message: message.outgoing_content.to_s.presence,
      attachmentUrl: attachment.download_url,
      attachmentType: zernio_attachment_type(attachment),
      attachmentName: zernio_attachment_name(attachment)
    }.compact

    response = if conv_id.present?
                 post("/inbox/conversations/#{conv_id}/messages", body)
               else
                 # Outside the 24h window there is no free-form media send; this will only
                 # succeed if a window is open. (Business-initiated media needs a template.)
                 post('/inbox/conversations', body.merge(participantId: normalize_recipient(phone_number)))
               end
    process_zernio_response(response, message)
  end

  # Chatwoot attachment.file_type -> Zernio attachmentType enum (image|video|audio|file).
  def zernio_attachment_type(attachment)
    case attachment.file_type
    when 'image' then 'image'
    when 'video' then 'video'
    when 'audio' then 'audio'
    else 'file'
    end
  end

  # WhatsApp shows "Untitled" for a document sent without a name; pass the stored filename.
  def zernio_attachment_name(attachment)
    return unless attachment.file_type == 'file'
    return unless attachment.file.respond_to?(:filename)

    attachment.file.filename.to_s.presence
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
