# frozen_string_literal: true

# Wording of the app seats of a billing account, shared by the page of the
# seats and the section on the account page.
module AppSeatsHelper
  # The term of a contract (AppSeats::Contract) in words: "until further
  # notice", "until 31 March 2027", and for one that has not started yet
  # "from 1 January 2027".
  def app_seat_period(contract)
    key = 'views.billing_accounts.app_seats.period'
    last_day = contract.last_day && l(contract.last_day, format: :long)
    if contract.upcoming?
      first_day = l(contract.starts_at.to_date, format: :long)
      return last_day ? t("#{key}.from_until", from: first_day, until: last_day) : t("#{key}.from", from: first_day)
    end

    last_day ? t("#{key}.until", until: last_day) : t("#{key}.open_end")
  end
end
