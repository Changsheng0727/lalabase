# frozen_string_literal: true

# The language of an invitation, on the page that sends one and on the two pages
# that take its token.
module Organisations
  module InvitationsHelper
    # A language by its own name ("Deutsch", "English"), whatever the page is in.
    def invitation_language_name(locale)
      t("member_management.languages.#{locale}", default: locale.to_s)
    end

    # [[name, value], ...] for the language field of the invitation form.
    def invitation_language_options
      I18n.available_locales.map { |locale| [invitation_language_name(locale), locale.to_s] }
    end

    # One link per other language on a page that takes an invitation token. The block
    # gives the address of the page in that language (`?locale=`, the token kept).
    # Each link is written in ITS language ("Show this page in English" on the
    # German page): whoever needs it cannot read the page as it stands. A click is
    # the person's own choice and is remembered like any `?locale=`.
    def invitation_other_language_links(link_class:)
      (I18n.available_locales - [I18n.locale]).map do |locale|
        text = t('views.organisations.accept_invitations.show.other_language',
                 locale: locale, language: invitation_language_name(locale))
        link_to text, yield(locale), lang: locale, hreflang: locale, class: link_class
      end
    end
  end
end
