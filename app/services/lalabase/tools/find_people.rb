# frozen_string_literal: true

module Lalabase
  module Tools
    # Lists people of the organisation's directory as JSON (People S3), the counterpart of
    # list_tickets for the directory. The match is the people page's own
    # (People::Directory#entries: one umlaut-normalized substring over the name with its
    # salutation, function, department, company, email and the values of the additional
    # details), so the page and the assistant find the same people, sorted by name.
    #
    # At most MAX_ENTRIES rows, with the true total and whether the list was cut. The rows carry
    # no contact details: those are get_person's, for the one person the model chose.
    class FindPeople < PeopleTool
      MAX_ENTRIES = 20

      # A handful of rows is cited, not all of them, like list_tickets: the rights gate needs
      # ONE citation with the people area, and every citation is a row under the answer.
      # Without any, an answer drawn on the list alone would count as content-free and reach
      # every reader unredacted.
      MAX_CITATIONS = 5

      # What an empty list says next, the way search_help names its second route. Measured
      # with a real model (28.10.2026): asked for the technical contact at a company, it
      # searched "Technik" among members only, found nobody and said so, while the person
      # stood there as a contact with the function "Technische Ansprechpartnerin". The search
      # is a part of one field, so a stem finds what a whole word misses.
      NO_MATCH_NEXT_STEP = 'Nobody matches. Before saying so, try a shorter word stem ("techn" finds ' \
                           'Technik and technisch), the company name or a surname, and leave kind out ' \
                           'so that members and contacts are both searched.'

      def self.tool_name
        'find_people'
      end

      def self.description
        "Searches the organisation's people directory: its members (people with a login here) " \
          'and its contacts (people without one, e.g. at customers or suppliers). Returns JSON: ' \
          "total, truncated and up to #{MAX_ENTRIES} people sorted by name, each with id, name, kind " \
          '(member or contact), function, department, company and last_contact (date and kind of ' \
          'the last meeting or ticket work, or null). Use it to answer who someone is, who is ' \
          'responsible for something and whom to contact. The query matches as a part of the ' \
          'name, function, department, company, email or additional details, ignoring case; ä, ö, ' \
          'ü and ß match ae, oe, ue and ss. Function and department are where responsibility is ' \
          'written down. Search ONE short word stem, never a phrase or question: "techn" finds ' \
          'Technik and technisch, a company name finds everyone who works there, a surname finds ' \
          'the person. A very short stem matches many people (two letters are part of many ' \
          'words), and the list stops at the first people by name: when it is truncated, search ' \
          'a longer stem. When a stem finds nobody, try another one or the company name before ' \
          'saying that nobody fits; never guess a person. Without query the first people by name ' \
          'are listed. Leave kind out unless the question asks only for members or only for contacts. ' \
          'For email, phone and other contact details call get_person with the id from this list. ' \
          "#{DATA_NOTE} Scoped to what the asking user may see."
      end

      def self.input_schema
        {
          type: 'object',
          properties: {
            query: { type: 'string',
                     description: 'One short word stem, e.g. "techn", "Nordlicht" or "Weber". Leave it out ' \
                                  'to list people by name.' },
            kind: { type: 'string', enum: People::Directory::KINDS,
                    description: 'all (default), members (with a login) or contacts (without one). Leave it ' \
                                 'out unless the question asks for one group only.' }
          },
          required: []
        }
      end

      def self.execute(args:, context:)
        list(lookup(context), symbolized(args), cite: true)
      end

      # The answer for a directory, shared with the MCP twin (McpFindPeople), which cites
      # nothing. People::Lookup asks the right before anything else and refuses a kind it does
      # not know: the page reads one as "all", and for the model that would be a filter it
      # believes it set and did not.
      def self.list(people, args, cite:)
        page = people.find(query: args[:query].to_s.strip, kind: args[:kind], limit: MAX_ENTRIES)
        payload = { total: page.total, truncated: page.total > MAX_ENTRIES,
                    data: page.entries.map { |entry| People::Lookup.row(entry) } }
        payload[:next_step] = NO_MATCH_NEXT_STEP if page.total.zero?
        citations = cite ? page.entries.first(MAX_CITATIONS).map { |entry| Lalabase::Citations.person(entry) } : []
        json_result(payload, citations: citations)
      rescue People::Lookup::Refused
        refused
      rescue People::Lookup::InvalidArgument => e
        Result.invalid_input(e.message)
      end
    end
  end
end
