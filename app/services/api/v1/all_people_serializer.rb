# frozen_string_literal: true

# The JSON of the people above the organisations for /api/v1 (API 1.19,
# all_people.list, all_people.show): the list of People::AcrossOrganisations and
# the card of People::MergedCard, for a client that holds a token.
#
# It reads nothing itself. Everything comes in as a value the reader built for the
# token's owner within the token's reach (Api::V1::AllPeopleController), so no shape
# here can name an organisation or a person the reader left out.
#
# It copies named keys only. The values it is handed also carry what the web's
# actions need (the merge, the lanes, what a form would edit, a takeover, whether a
# source can leave, the picture, what each source holds); none of it leaves here, and
# a member added to one of those values does not leave by itself either. A row
# carries no contact detail and no note; the card carries every value with the
# organisations that hold it, and the notes per source.
#
# Entry point: list
# Entry point: card
module Api
  module V1
    class AllPeopleSerializer
      # One page of the list, with its numbers and the organisations that took part.
      #
      # @param result [People::AcrossOrganisations::Result]
      def self.list(result)
        {
          data: result.rows.map { |row| row(row) },
          meta: {
            page: result.page,
            per_page: result.per_page,
            total: result.total,
            organisations: result.organisations.map { |organisation| organisation(organisation[:id], organisation[:name]) }
          }
        }
      end

      # One person of the list. Its id is the address of its first source: of the row as
      # listed, so a list narrowed to one organisation names the row by that organisation's
      # source. The card (.card) is always the whole person and names the first source of
      # all; every source's address opens it, so a client keeps the card's id.
      #
      # @param row [People::AcrossOrganisations::Row]
      def self.row(row)
        first = row.sources.first
        {
          id: People::MergedCard.address_of(first.organisation_id, first.fields[:id]),
          name: row.name,
          kind: row.kind,
          function: row.function,
          department: row.department,
          company: row.company,
          last_contact: row.last_contact && { on: row.last_contact[:on], kind: row.last_contact[:kind] },
          lead_organisation_id: row.lead,
          sources: row.sources.map do |source|
            { id: source.fields[:id], kind: source.fields[:kind],
              organisation: organisation(source.organisation_id, source.organisation_name) }
          end
        }
      end

      # One person's card: every field with the organisations that hold each value, the
      # sources with their notes, the last contact.
      #
      # @param card [People::MergedCard::Card]
      def self.card(card)
        {
          data: {
            id: card.address,
            name: card.name,
            kind: card.kind,
            lead_organisation_id: card.lead,
            fields: card.fields.map { |field| field(field) },
            sources: card.sources.map { |source| source(source) },
            last_contact: last_contact(card.last_contact)
          }
        }
      end

      def self.field(field)
        {
          key: field.key.to_s,
          label: field.label,
          differs: field.differs,
          values: field.values.map do |value|
            { text: value.text, kind: value.kind, organisation_ids: value.sources.map(&:organisation_id) }
          end
        }
      end

      def self.source(source)
        {
          id: source.address,
          kind: source.kind,
          name: source.name,
          notes: source.notes.presence,
          organisation: organisation(source.organisation_id, source.organisation_name)
        }
      end

      def self.last_contact(last)
        return nil if last.nil?

        { on: last[:on], kind: last[:kind], organisation: organisation(last[:organisation_id], last[:organisation_name]) }
      end

      def self.organisation(id, name)
        { id: id, name: name }
      end

      private_class_method :field, :source, :last_contact, :organisation
    end
  end
end
