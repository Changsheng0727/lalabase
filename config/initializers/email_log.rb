# frozen_string_literal: true

# Every mailer logs what it delivers: one callback on ActionMailer::Base, so it
# reaches the application's mailers, Devise::Mailer and any mailer added later.
# The row is written by EmailLogs::RecordDelivery (what it stores and what it
# never stores is explained there). Registered once at boot; the service is
# looked up at each delivery, so a code reload in development changes nothing here.
ActiveSupport.on_load(:action_mailer) do
  around_deliver do |mailer, delivery|
    begin
      delivery.call
    rescue StandardError => e
      EmailLogs::RecordDelivery.call(mailer: mailer, error: e)
      raise
    end
    EmailLogs::RecordDelivery.call(mailer: mailer)
  end
end
