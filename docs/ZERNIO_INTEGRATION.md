# مواصفة تكامل Zernio كمزوّد واتساب أصلي في Chatwoot (fork: artal)
**Zernio WhatsApp Provider — Native Integration Spec for self-hosted Chatwoot (artal fork)**

> الهدف: إضافة "Zernio" كخيار مزوّد أصلي عند إنشاء قناة واتساب في Chatwoot (بجانب Twilio و WhatsApp Cloud)، بدلاً من تويليو — لخفض التكلفة (أسعار ميتا بلا هامش + ~2$/شهر للرقم)، مع بقاء تويليو والبيانات كما هي، ودون n8n.
>
> هذا المستند هو أيضًا **سجل التحديثات** المطلوب: عند كل ترقية لـ Chatwoot تُراجَع منه التعديلات وتُعاد إن لزم (القسم 9).

---

## 0) ملخّص القرار والمعمارية

- Chatwoot يوجّه كل مزوّد واتساب عبر `Channel::Whatsapp#provider_service` إلى صف خدمة ينفّذ واجهة موحّدة. نضيف `Whatsapp::Providers::ZernioService`.
- الوارد (incoming) يأتي عبر **webhook مستقل لـ Zernio** (مسار + Controller + خدمة رسائل واردة)، لأن صيغة Zernio تختلف عن صيغة ميتا.
- **بيانات الاعتماد** تُخزَّن في `channel_whatsapp.provider_config` (jsonb) — لا أعمدة جديدة، لا migration، لا حذف بيانات.

```
                         (صادر / outbound)
Chatwoot Agent/System → Channel::Whatsapp#send_message/send_template
   → ZernioService (HTTParty) → Zernio REST API → Meta → WhatsApp

                         (وارد / inbound)
WhatsApp → Meta → Zernio → webhook (message.received)
   → Webhooks::ZernioController → ZernioEventsJob → IncomingMessageZernioService
   → Chatwoot Conversation/Message
```

---

## 0.1) نموذج SaaS: عزل كامل لكل حساب (القرار المعتمد)

- **بيانات الاعتماد لكل Inbox/حساب:** `provider_config = { api_key, account_id, webhook_secret }`. **لا مفتاح مركزي** — كل عميل يربط حساب Zernio ورقمه ومفتاحه الخاص (عزل الفواتير والأرقام). نفس نمط `whatsapp_cloud` (مفتاح لكل قناة).
- **تفعيل انتقائي (لبعض الحسابات فقط):** بوابة على مستوى الحساب `whatsapp_zernio` في `config/features.yml`؛ لا يظهر خيار "Zernio" عند إنشاء القناة إلا للحسابات المُفعّلة. تفعّلها لكل حساب من Super Admin أو `account.enable_features('whatsapp_zernio')`.
- **الإرسال "الأساسي" لحساب/وكلاء معيّنين:** أنشئ Inbox من نوع Zernio لذلك الحساب؛ كل إرسال في محادثاته (شات الوكيل + API عبر `inbox_id`) يمر عبر Zernio تلقائيًا. خصّص وكلاء عبر عضوية الـ Inbox.
- **توجيه الوارد بلا لبس بين العملاء:** ابحث عن القناة بمطابقة `provider_config['account_id']` مع حساب الحمولة (كل حساب Zernio له `account_id` مختلف).
- على مستوى النظام: فقط `ZERNIO_API_BASE_URL` (اختياري) — **لا** `ZERNIO_API_KEY` مركزي.

---

## 1) واجهة Zernio API (المؤكّد من وثائقهم + اختبار المفتاح)

> اختُبر المفتاح فعليًا: `GET /accounts` يعمل لكن أرجع `{"accounts": []}` — أي **لا رقم واتساب مربوط بعد**؛ يجب ربط رقم من لوحة Zernio ليظهر `accountId` وتُختبر القوالب/الإرسال.

- **Base URL:** `https://zernio.com/api/v1` (قابل للضبط عبر متغيّر بيئة `ZERNIO_API_BASE_URL`).
- **المصادقة:** ترويسة `Authorization: Bearer <ZERNIO_API_KEY>` + `Content-Type: application/json`.
- **مُعرّفات مهمة:** `accountId` = مُعرّف حساب واتساب الاجتماعي في Zernio (يُخزَّن في provider_config)، وأحيانًا `profileId`.
- **القوالب:** `GET /v1/whatsapp/templates?accountId=<id>` → `{ success, data: [ {id, name, status, category, language, components} ] }` (status مثل APPROVED/PENDING…).
- **الإرسال:** نقطة إرسال رسالة (نص/قالب/وسائط/تفاعلي)؛ ولبدء محادثة مع رقم جديد: `POST /v1/inbox/conversations`.
- **الويبهوك الوارد:** حدث `message.received` (وأيضًا `comment.received`, `reaction.received`, وأحداث حالة التسليم). الحمولة `data`: `messageId, conversationId, platform:"whatsapp", direction:"incoming", text, sender:{id, name, phoneNumber (E.164)}, timestamp, metadata:{interactiveType, quotedMessageId}`.
- **أمان الويبهوك:** توقيع `HMAC-SHA256` عبر `ZERNIO_WEBHOOK_SECRET`.
- **مراجع رسمية للتأكد من نماذج الطلبات الدقيقة:** `github.com/zernio-dev/zernio-php` و `github.com/zernio-dev/chat-sdk-adapter` و `docs.zernio.com`.

> ⚠️ **بنود تحتاج تأكيدًا نهائيًا من حسابك/وثائق Zernio قبل الكتابة النهائية:** نص جسم طلب «إرسال نص» و«إرسال قالب» بالضبط (أسماء الحقول)، وكيف تُمرَّر متغيّرات القالب (`{{1}},{{2}}`)، والحقل الحامل لرقم العمل في الويبهوك (لتوجيهه للقناة الصحيحة). كل هذه دقيقة في `docs.zernio.com` بعد تسجيلك.

---

## 2) واجهة مزوّد Chatwoot (المؤكّد من كود نسختك)

`Channel::Whatsapp` (`app/models/channel/whatsapp.rb`) يفوّض هذه الدوال إلى `provider_service`:
- `send_message(phone_number, message)`
- `send_template(phone_number, template_info, message)`
- `sync_templates`
- `media_url(media_id)`
- `api_headers`
- والتحقق: `validate_provider_config?`

الصف الأساس `Whatsapp::Providers::BaseService` يوفّر مساعدات: `process_response(response, message)` (يتوقّع نجاحًا بصيغة ميتا `parsed_response['messages'].first['id']`)، `handle_error`, `recipient_params`. **لأن استجابة Zernio مختلفة الشكل، سنعيد تعريف `process_response` (أو نستخرج مُعرّف الرسالة داخل دوال الإرسال).**

القوالب تُخزَّن في العمود `channel_whatsapp.message_templates` (jsonb) عبر `sync_templates` (نفس ما يفعله whatsapp_cloud).

---

## 3) الملفات — إضافة/تعديل

| # | الملف | النوع | تعارض عند الترقية |
|---|---|---|---|
| 1 | `app/services/whatsapp/providers/zernio_service.rb` | **جديد** | ❌ |
| 2 | `app/services/whatsapp/incoming_message_zernio_service.rb` | **جديد** | ❌ |
| 3 | `app/controllers/webhooks/zernio_controller.rb` | **جديد** | ❌ |
| 4 | `app/jobs/webhooks/zernio_events_job.rb` | **جديد** | ❌ |
| 5 | `config/routes.rb` | تعديل (سطران) | نادر |
| 6 | `app/models/channel/whatsapp.rb` | تعديل (`PROVIDERS` + `provider_service`) | نادر |
| 7 | الواجهة الأمامية: مكوّن إضافة قناة واتساب (Vue) | تعديل | نادر |
| 8 | `config/locales/en.yml` (تسميات الواجهة) | تعديل صغير | نادر |
| 9 | `docs/ZERNIO_INTEGRATION.md` (هذا المستند) | **جديد** | ❌ |

> القاعدة: **الملفات الجديدة لا تتعارض أبدًا** عند دمج تحديثات upstream. التعديلات الصغيرة على (routes, whatsapp.rb, الواجهة, en.yml) هي فقط ما قد يحتاج مراجعة — وكلها موثّقة في القسم 9.

---

## 4) الكود — مزوّد الإرسال (`zernio_service.rb`)

```ruby
class Whatsapp::Providers::ZernioService < Whatsapp::Providers::BaseService
  # provider_config المتوقّع:
  #   api_key        : مفتاح Zernio (Bearer)
  #   account_id     : accountId في Zernio (حساب واتساب)
  #   webhook_secret : لتحقق HMAC للوارد
  #   (اختياري) profile_id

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
      to: phone_number,
      template: {
        name: template_info[:name],
        language: template_info[:lang_code],
        # حوّل processed_params {"1"=>..,"2"=>..} إلى صيغة Zernio للمتغيّرات
        variables: zernio_template_variables(template_info)
      }
    }
    response = HTTParty.post("#{api_base_path}/whatsapp/messages",
                             headers: api_headers, body: body.to_json)
    process_zernio_response(response, message)
  end

  def sync_templates
    whatsapp_channel.mark_message_templates_updated
    templates = fetch_templates
    return if templates.blank?
    normalized = templates.map { |t| normalize_template(t) }
    whatsapp_channel.account.update_cache_key('inbox') if normalized != whatsapp_channel.message_templates
    # rubocop:disable Rails/SkipsModelValidations
    whatsapp_channel.update_columns(message_templates: normalized, message_templates_last_updated: Time.current)
    # rubocop:enable Rails/SkipsModelValidations
  end

  def validate_provider_config?
    response = HTTParty.get("#{api_base_path}/whatsapp/templates",
                            headers: api_headers, query: { accountId: account_id })
    response.success?
  end

  def api_headers
    { 'Authorization' => "Bearer #{whatsapp_channel.provider_config['api_key']}",
      'Content-Type' => 'application/json' }
  end

  def media_url(media_id)
    "#{api_base_path}/media/#{media_id}" # ← أكّد المسار الفعلي من وثائق Zernio
  end

  private

  def account_id   = whatsapp_channel.provider_config['account_id']
  def api_base_path = ENV.fetch('ZERNIO_API_BASE_URL', 'https://zernio.com/api/v1')

  def send_text_message(phone_number, message)
    body = { accountId: account_id, to: phone_number, type: 'text',
             text: { body: message.outgoing_content } }
    response = HTTParty.post("#{api_base_path}/whatsapp/messages",
                             headers: api_headers, body: body.to_json)
    process_zernio_response(response, message)
  end

  def send_attachment_message(phone_number, message)
    attachment = message.attachments.first
    type = %w[image audio video].include?(attachment.file_type) ? attachment.file_type : 'document'
    body = { accountId: account_id, to: phone_number, type: type,
             type => { link: attachment.download_url, caption: message.outgoing_content } }
    response = HTTParty.post("#{api_base_path}/whatsapp/messages",
                             headers: api_headers, body: body.to_json)
    process_zernio_response(response, message)
  end

  # استجابة Zernio ليست بصيغة ميتا؛ استخرج مُعرّف الرسالة (أكّد اسم الحقل: data.messageId)
  def process_zernio_response(response, message)
    parsed = response.parsed_response
    if response.success? && parsed.is_a?(Hash) && parsed['success'] != false
      (parsed.dig('data', 'messageId') || parsed['messageId'])
    else
      message.external_error = error_message(response)
      message.status = :failed
      message.save!
      nil
    end
  end

  def error_message(response)
    p = response.parsed_response
    (p.is_a?(Hash) ? (p['error'] || p['message']) : nil) || "HTTP #{response.code}"
  end

  def fetch_templates
    response = HTTParty.get("#{api_base_path}/whatsapp/templates",
                            headers: api_headers, query: { accountId: account_id })
    response.success? ? Array(response.parsed_response['data']) : []
  end

  # حوّل قالب Zernio إلى نفس شكل message_templates الذي يتوقّعه Chatwoot (name/status/language/components…)
  def normalize_template(t)
    {
      'id' => t['id'], 'name' => t['name'], 'status' => t['status']&.downcase,
      'language' => t['language'], 'category' => t['category']&.downcase,
      'components' => t['components']
    }
  end

  # حوّل processed_params الرقمية إلى صيغة متغيّرات Zernio
  def zernio_template_variables(template_info)
    params = template_info.dig(:processed_params, :body) || template_info[:processed_params] || {}
    params # ← عدّل حسب ما تتوقّعه Zernio (مصفوفة مرتّبة أو كائن مرقّم)
  end
end

Whatsapp::Providers::ZernioService.prepend_mod_with('Whatsapp::Providers::ZernioService')
```

> النقاط المعلّمة بـ«أكّد» تُحسم بسطر أو سطرين بعد الاطلاع على وثائق Zernio بحسابك.

---

## 5) توجيه المزوّد في النموذج (`channel/whatsapp.rb`)

تعديلان صغيران فقط:

```ruby
# (1) أضف zernio للمزوّدين المسموحين
PROVIDERS = %w[default whatsapp_cloud zernio].freeze

# (2) داخل provider_service أضف فرع zernio
def provider_service
  case provider
  when 'whatsapp_cloud'
    Whatsapp::Providers::WhatsappCloudService.new(whatsapp_channel: self)
  when 'zernio'
    Whatsapp::Providers::ZernioService.new(whatsapp_channel: self)
  else
    Whatsapp::Providers::Whatsapp360DialogService.new(whatsapp_channel: self)
  end
end
```

ملاحظة: `should_auto_setup_webhooks?` مقيّد بـ `whatsapp_cloud` — جيد، فلن يحاول Chatwoot ضبط webhook ميتا لقناة Zernio (نحن نضبط webhook Zernio من لوحتهم يدويًا/عبر API).

---

## 6) الوارد — Route + Controller + Job + Service

**Route** (`config/routes.rb`, بجانب أسطر webhooks الأخرى):
```ruby
get  'webhooks/zernio', to: 'webhooks/zernio#verify'          # إن احتاج Zernio تحقّق GET
post 'webhooks/zernio', to: 'webhooks/zernio#process_payload'
```

**Controller** (`app/controllers/webhooks/zernio_controller.rb`):
```ruby
class Webhooks::ZernioController < ActionController::API
  def process_payload
    return head :unauthorized unless valid_signature?
    Webhooks::ZernioEventsJob.perform_later(params.to_unsafe_hash)
    head :ok
  end

  private

  def valid_signature?
    secret = ENV['ZERNIO_WEBHOOK_SECRET'].presence
    return true if secret.blank? # في الاختبار فقط
    expected = OpenSSL::HMAC.hexdigest('SHA256', secret, request.raw_post)
    sig = request.headers['X-Zernio-Signature'].to_s.delete_prefix('sha256=')
    ActiveSupport::SecurityUtils.secure_compare(sig, expected)
  end
end
```

**Job** (`app/jobs/webhooks/zernio_events_job.rb`): يستدعي الخدمة.

**Incoming Service** (`app/services/whatsapp/incoming_message_zernio_service.rb`): يرث/يستفيد من `Whatsapp::IncomingMessageBaseService` (موجود في نسختك) — يحدّد القناة عبر `provider_config.account_id` (أو رقم العمل في الحمولة)، ثم ينشئ/يجد جهة الاتصال عبر `sender.phoneNumber`، ثم المحادثة والرسالة. (استعن بـ `incoming_message_whatsapp_cloud_service.rb` كمرجع للنمط.)

> مفتاح التوجيه: خزّن `account_id` الخاص بـ Zernio في `provider_config`، وابحث عن القناة بـ:
> `Channel::Whatsapp.where(provider: 'zernio').find { |c| c.provider_config['account_id'] == payload_account_id }`.

---

## 7) الواجهة الأمامية (إضافة خيار "Zernio")

في مكوّن إنشاء قناة واتساب (Vue) — حيث تُعرض خيارات المزوّد (`whatsapp_cloud`, `default/360dialog`) — أضف خيار `zernio` وحقول إدخاله:
- **API Key** (يُخزَّن في `provider_config.api_key`)
- **Zernio Account ID** (`provider_config.account_id`)
- **Phone Number** (حقل القناة `phone_number`)
- **Webhook Secret** (اختياري، `provider_config.webhook_secret`)

أضف التسميات في `config/locales/en.yml`. (ابحث في `app/javascript` عن `whatsapp_cloud` لتحديد الملف الدقيق.)

---

## 8) القوالب والمتغيّرات

- `sync_templates` يجلب من `GET /v1/whatsapp/templates?accountId=` ويطبّعها إلى `message_templates`.
- عند الإرسال، نظامك يرسل `template_params.processed_params` (نفس ما وثّقناه لتويليو). دالة `zernio_template_variables` تحوّلها لصيغة Zernio.
- **مهم:** نافذة 24 ساعة — خارجها يجب استخدام قالب (كما في تويليو). المنطق نفسه في Chatwoot يبقى.

---

## 9) 🔄 سجل التحديثات (يُقرأ عند كل ترقية لـ Chatwoot)

عند دمج upstream في فرع `artal`:
1. **الملفات الجديدة** (1–4، 9 في جدول القسم 3): تبقى تلقائيًا، لا إجراء.
2. **راجع هذه التعديلات الصغيرة وأعِد تطبيقها إن حدث تعارض:**
   - `app/models/channel/whatsapp.rb`: `PROVIDERS` يحوي `zernio`، و`provider_service` فيه فرع `when 'zernio'`.
   - `config/routes.rb`: سطرا `webhooks/zernio`.
   - الواجهة الأمامية: خيار `zernio` + حقوله.
   - `config/locales/en.yml`: تسميات zernio.
3. بعد الترقية: `sync_templates` لقناة Zernio + إرسال رسالة اختبار.
4. إن غيّر upstream بنية `base_service`/`provider_service` جذريًا: طابِق `zernio_service.rb` مع التوقيع الجديد (نادر).

> بديل أقوى لتقليل التعارض: ضع كل منطق Zernio في وحدة `prepend` منفصلة تُحقن عبر `prepend_mod_with` (النمط الذي تستخدمه Chatwoot أصلًا في نهاية كل ملف) — فيبقى تعديلك خارج ملفات upstream قدر الإمكان.

---

## 10) خطة التنفيذ والاختبار (بلا تعطيل)

1. **أنت:** حساب Zernio + ربط الرقم الجديد + `api_key` + `account_id` + ضبط webhook Zernio على `https://app.chat.artal.cloud/webhooks/zernio`.
2. **الكود:** إضافة الملفات أعلاه في فرع `artal`.
3. **البناء والنشر:** دفع لفرع `artal` → بناء الصورة (~45 دقيقة) → نشر (تلقائي عبر webhook النشر، أو يدوي).
4. **الاختبار:** أنشئ قناة واتساب من نوع Zernio بالرقم الجديد → أرسل نصًا وقالبًا → تحقق من الوارد. **تويليو (الرقم القديم) يبقى يعمل بالتوازي.**
5. **التشغيل:** وجّه نظام التوظيف تدريجيًا للقناة الجديدة.
6. **التراجع:** إن تعطّل شيء، احذف قناة Zernio فقط — تويليو والبيانات سليمة.

---

## 11) المتطلبات منك لإكمال الكتابة النهائية للكود
1. تسجيلك في Zernio + `api_key` + `account_id` (لا تلصق المفتاح في المحادثة — ضعه لاحقًا في الواجهة/متغيّر بيئة).
2. من `docs.zernio.com` (بعد الدخول): نص جسم «إرسال نص» و«إرسال قالب» الدقيق + صيغة متغيّرات القالب + مسار الوسائط + الحقل الحامل لرقم العمل في الويبهوك + اسم ترويسة التوقيع.

بهذه الأربعة أحسم النقاط المعلّمة بـ«أكّد» وأكتب الكود النهائي الجاهز للبناء.

---

## 12) ✅ العقد المؤكّد من الاختبار الحيّ (2026-09-06)

اختُبر بحساب Zernio فيه رقم مربوط ("Sanad Auto" ‏+966 53 387 2862، Coexistence مفعّل، الحد TIER_250):

- **Base:** `https://zernio.com/api/v1` — **Auth:** `Authorization: Bearer <API_KEY>`.
- **⚠️ `accountId` = المُعرّف الداخلي لـ Zernio** (`accounts[]._id`، 24‑hex)، **وليس** `wabaId`. يُجلب من `GET /accounts`. (يُخزَّن في `provider_config['account_id']`.) — هذا سبب خطأ «Invalid accountId format» عند استخدام wabaId.
- **GET /accounts** → `{ accounts:[{ _id, platform:"whatsapp", displayName, username:"+9665..", metadata:{ wabaId, phoneNumberId, displayPhoneNumber, isCoexistence, messagingLimitTier:"TIER_250", metaStatus:"CONNECTED" }, profileId }] }`.
- **GET /whatsapp/templates?accountId=<_id>** → `{ success:true, templates:[{id,name,status,category,language,components}] }` (اقرأ المفتاح `templates`، وليس `data`).
- **GET /inbox/conversations?accountId=<_id>** → `{ data:[{ id, accountId, participantId:"9665..", participantUsername:"+9665..", lastMessage, updatedTime, unreadCount }], pagination }` — للوارد/المزامنة، وطابِق جهة الاتصال بـ `participantUsername`.
- **إرسال قالب لرقم جديد:** `POST /v1/inbox/conversations` بجسم `{ accountId, participantId:"E164 بلا +", templateName, templateLanguage, components:[...] }`.
- **إرسال داخل محادثة قائمة:** نقطة send-message (نص/قالب/مرفق/أزرار).
- **🎯 صيغة متغيّرات القالب = صيغة ميتا:** `components:[{ type:'body', parameters:[{type:'text', text:'Sarah'}, ...] }]` → **أعِد استخدام تحويل `processed_params → components` الموجود في `whatsapp_cloud_service` كما هو تقريبًا.**
- **SDK رسمي مرجعي:** `@zernio/node` و PHP.

**يتبقّى تأكيده أثناء البرمجة/الاختبار (ثانوي):** المسار الدقيق لإرسال نص داخل محادثة قائمة، واسم ترويسة توقيع الويبهوك، وحقل الحساب في حمولة الويبهوك (للتوجيه) — كلها من `@zernio/node` أو اختبار حيّ.

**تحسين UX للكونكتور:** بدل أن يلصق المستخدم المُعرّف يدويًا، تأخذ الواجهة `api_key` ثم تستدعي `GET /accounts` وتعرض الأرقام المربوطة ليختار المستخدم — فيُخزَّن `_id` الصحيح تلقائيًا (يمنع خطأ wabaId).
