# frozen_string_literal: true

require 'rails_helper'

# The rules of a ticket field have a shape (TicketAttributeDefinition::RuleShape). The
# form of a field refuses a rule of another shape like any other invalid field: 422, the
# edit form with the message, nothing stored. A rule stored in another shape anyway never
# makes the field apply to more tickets, so the tickets of the project still take a change
# of a custom attribute and still render, and so do the list of fields and the form of a
# field.
#
# The form's "required" box and the readers agree: ticked, the flag is stored as true and
# the tickets of the project need the field; unticked (or not posted at all, by a form loaded
# before the box had its hidden false), it is stored as false. A checkbox field offers no box
# and is stored as not required. Number inputs are stored as numbers, and a refused one is
# shown again. A save keeps the stored rules the form does not render; a stored condition is
# shown with a box that removes it. The box and the list's badge read the flag as the tickets
# do; a flag an earlier form stored as the text "true" was never in effect, and the form and
# the list say that it applies once the field is saved.
RSpec.describe 'Ticket field rules: their shape', :ci_guard, type: :request do
  let(:organisation) { create(:organisation) }
  let(:project) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation) } }
  let(:admin) { ActsAsTenant.with_tenant(organisation) { create(:user) } }
  let!(:definition) do
    ActsAsTenant.with_tenant(organisation) { create(:ticket_attribute_definition, project: project, name: 'probe_field') }
  end
  let!(:ticket) do
    ActsAsTenant.with_tenant(organisation) { create(:ticket, project: project, organisation: organisation, creator: admin) }
  end

  before do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: admin, organisation: organisation, role: create(:admin_role, organisation: organisation),
                          active: true)
    end
    sign_in admin
  end

  def save_field(rules)
    patch organisation_project_ticket_attribute_definition_path(organisation, project, definition),
          params: { ticket_attribute_definition: { field_type: 'text', labels: { de: 'Probe', en: 'Probe' } }.merge(rules) }
  end

  def stored_rules
    definition.reload.attributes.slice('visibility_rules', 'validation_rules')
  end

  # Whether a ticket of the project takes this value of the field through the model.
  def ticket_takes(value)
    ActsAsTenant.with_tenant(organisation) { Ticket.find(ticket.id).update(custom_attributes: { 'probe_field' => value }) }
  end

  describe 'saving a field' do
    {
      'attribute_equals as a list' => [{ visibility_rules: { attribute_equals: ['x'] } }, :visibility_rules],
      'ticket_type as a hash' => [{ visibility_rules: { ticket_type: { a: 'x' } } }, :visibility_rules],
      'required_if as a list' => [{ validation_rules: { required: 'true', required_if: ['x'] } }, :validation_rules],
      'min_length as a list' => [{ validation_rules: { min_length: %w[1 2] } }, :validation_rules]
    }.each do |name, (rules, column)|
      it "refuses #{name} with the edit form and stores nothing" do
        before = stored_rules

        save_field(rules)

        expect(response).to have_http_status(:unprocessable_content)
        message = definition.errors.generate_message(column, :invalid_shape)
        expect(CGI.unescapeHTML(response.body)).to include(message)
        expect(stored_rules).to eq(before)
      end
    end

    it 'refuses a new field with a rule of another shape with the form and creates nothing' do
      expect do
        post organisation_project_ticket_attribute_definitions_path(organisation, project),
             params: { ticket_attribute_definition: { field_type: 'text', labels: { de: 'Neu', en: 'New' },
                                                      validation_rules: { required_if: ['x'] } } }
      end.not_to change(TicketAttributeDefinition, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(CGI.unescapeHTML(response.body)).to include(definition.errors.generate_message(:validation_rules, :invalid_shape))
    end

    it 'saves what the form of a field sends, the flag as true' do
      save_field(validation_rules: { required: 'true', min_length: '2', max_length: '40' })

      expect(response).to redirect_to(organisation_project_ticket_attribute_definitions_path(organisation, project))
      expect(stored_rules['validation_rules']).to eq('required' => true, 'min_length' => 2, 'max_length' => 40)
    end

    # A form loaded before the box had its hidden false posts nothing for an unticked box.
    it 'stores false when the form posts no box' do
      definition.update_columns(validation_rules: { 'required' => true })
      expect(ticket_takes('')).to be(false)

      save_field(validation_rules: { min_length: '', max_length: '' })

      expect(response).to redirect_to(organisation_project_ticket_attribute_definitions_path(organisation, project))
      expect(stored_rules['validation_rules']).to include('required' => false)
      expect(ticket_takes('')).to be(true)
    end

    { '1e3' => 1000, '.5' => 0.5, '-2' => -2, '2.50' => 2.5, '12' => 12,
      '9007199254740993' => 9_007_199_254_740_993, '1e23' => 10**23,
      # a fraction a Float cannot hold exactly stays the text typed
      '9007199254740993.5' => '9007199254740993.5' }.each do |typed, number|
      it "stores #{typed} typed into a number input as #{number}" do
        save_field(validation_rules: { required: 'false', min_length: typed, max_length: '' })

        expect(response).to redirect_to(organisation_project_ticket_attribute_definitions_path(organisation, project))
        expect(stored_rules['validation_rules']).to include('min_length' => number, 'max_length' => '')
      end
    end

    # A rule's number stays within 30 digits: reading a text with a large exponent exactly takes
    # a long time, and a larger number does not fit the database.
    # BigDecimal reads an exponent beyond its range as zero: 1e-99999999999999999999 would be 0.
    ['1e400', '1e999999999999999999', '1e-99999999999999999999', "#{'9' * 400}.5"].each do |typed|
      it "refuses #{typed[0, 24]} typed into a number input with a message naming the input" do
        save_field(validation_rules: { required: 'false', min_length: typed, max_length: '' })

        expect(response).to have_http_status(:unprocessable_content)
        expect(CGI.unescapeHTML(Nokogiri::HTML(response.body).text)).to include('Min. Länge ist keine gültige Zahl')
        expect(stored_rules['validation_rules']).to eq({})
      end
    end

    it 'shows a refused number again in the form, and names its input' do
      save_field(validation_rules: { required: 'false', min_length: '1.', max_length: '' })

      expect(response).to have_http_status(:unprocessable_content)
      page = Nokogiri::HTML(response.body)
      input = page.at_css("input[name='ticket_attribute_definition[validation_rules][min_length]']")
      expect(input['value']).to eq('1.')
      message = TicketAttributeDefinition.new.errors.generate_message(
        :base, :rule_not_a_number, rule: TicketAttributeDefinition.human_attribute_name(:validation_rule_min_length), value: '1.'
      )
      expect(message).to include('Min. Länge')
      expect(CGI.unescapeHTML(page.text)).to include(message)
    end

    it 'stores an unticked box as false' do
      definition.update_columns(validation_rules: { 'required' => true })

      save_field(validation_rules: { required: 'false', min_length: '', max_length: '' })

      expect(response).to redirect_to(organisation_project_ticket_attribute_definitions_path(organisation, project))
      expect(stored_rules['validation_rules']).to include('required' => false)
    end

    it 'makes a field ticked in the form required on the tickets of the project' do
      save_field(validation_rules: { required: 'true', min_length: '', max_length: '' })

      expect(ticket_takes('')).to be(false)
      expect(ticket_takes('value')).to be(true)
    end

    # The form renders required, min_length and max_length only. Replacing the whole column
    # dropped a required_if, and a label renamed made a conditional field required for every
    # ticket.
    it 'keeps the stored rules the form does not render' do
      kept = { 'required_if' => { 'attribute' => 'kind', 'value' => 'external' }, 'min_value' => '1', 'max' => 9,
               'an_older_key' => ['x'] }
      definition.update_columns(validation_rules: { 'required' => true, 'min_length' => '3' }.merge(kept))

      save_field(labels: { de: 'Umbenannt', en: 'Renamed' },
                 validation_rules: { required: 'true', min_length: '', max_length: '' })

      expect(response).to redirect_to(organisation_project_ticket_attribute_definitions_path(organisation, project))
      expect(stored_rules['validation_rules'])
        .to eq({ 'required' => true, 'min_length' => '', 'max_length' => '' }.merge(kept))
      expect(definition.reload.requirement).to eq(:conditional)
      expect(ticket_takes('')).to be(true)
    end

    # The box showed such a field as not required, and the save stores what the box showed.
    it 'leaves out a stored rule of another shape instead of refusing the save' do
      definition.update_columns(validation_rules: { 'required' => true, 'required_if' => ['x'], 'min_value' => 'abc' })

      save_field(validation_rules: { required: 'false', min_length: '', max_length: '' })

      expect(response).to redirect_to(organisation_project_ticket_attribute_definitions_path(organisation, project))
      expect(stored_rules['validation_rules']).to eq('required' => false, 'min_length' => '', 'max_length' => '')
    end

    describe 'a flag an earlier form stored as the text "true"' do
      before { definition.update_columns(validation_rules: { 'required' => 'true', 'min_length' => '', 'max_length' => '' }) }

      it 'asks nothing of the tickets until the field is saved in its form' do
        expect(ticket_takes('')).to be(true)
      end

      it 'applies once the field is saved in its form, also when nothing else changed' do
        save_field(validation_rules: { required: 'true', min_length: '', max_length: '' })

        expect(stored_rules['validation_rules']).to eq('required' => true, 'min_length' => '', 'max_length' => '')
        expect(ticket_takes('')).to be(false)
      end

      it 'is stored as false when the box is unticked' do
        save_field(validation_rules: { required: 'false', min_length: '', max_length: '' })

        expect(stored_rules['validation_rules']).to include('required' => false)
        expect(ticket_takes('')).to be(true)
      end
    end
  end

  describe 'the form and the list of fields' do
    let(:box_name) { 'ticket_attribute_definition[validation_rules][required]' }

    def edit_page
      get edit_organisation_project_ticket_attribute_definition_path(organisation, project, definition)
      expect(response).to have_http_status(:ok)
      Nokogiri::HTML(response.body)
    end

    # The badge of the field's row: 'in_effect', 'conditional', 'pending' or nil.
    def badge
      get organisation_project_ticket_attribute_definitions_path(organisation, project)
      expect(response).to have_http_status(:ok)
      row = Nokogiri::HTML(response.body).at_css("turbo-frame#attribute_#{definition.id}")
      badges = row.css('[data-required-badge]')
      expect(badges.size).to be <= 1
      badges.first&.[]('data-required-badge')
    end

    def badge_shown?
      !badge.nil?
    end

    {
      'true' => [{ 'required' => true }, true, 'in_effect'],
      'true with a condition' => [{ 'required' => true, 'required_if' => { 'attribute' => 'kind', 'value' => 'x' } }, true,
                                  'conditional'],
      'true with an empty condition' => [{ 'required' => true, 'required_if' => {} }, true, 'in_effect'],
      'the text "true"' => [{ 'required' => 'true' }, true, 'pending'],
      'false' => [{ 'required' => false }, false, nil],
      'the text "false"' => [{ 'required' => 'false' }, false, nil],
      # The field asks nothing of any ticket: the condition cannot hold.
      'true with a condition of another shape' => [{ 'required' => true, 'required_if' => ['x'] }, false, nil]
    }.each do |name, (rules, ticked, expected_badge)|
      it "#{ticked ? 'ticks' : 'leaves unticked'} the box and shows #{expected_badge || 'no'} badge for #{name}" do
        definition.update_columns(validation_rules: rules)

        page = edit_page
        expect(page.at_css("input[type=checkbox][name='#{box_name}']")['checked'].present?).to be(ticked)
        expect(page.at_css('[data-required-pending]').present?).to be(expected_badge == 'pending')
        expect(badge).to eq(expected_badge)
      end
    end

    %w[de en].each do |locale|
      it "says on the form and the list that a pending flag applies once saved, in #{locale}" do
        definition.update_columns(validation_rules: { 'required' => 'true' })

        get edit_organisation_project_ticket_attribute_definition_path(organisation, project, definition, locale: locale)
        expect(Nokogiri::HTML(response.body).at_css('[data-required-pending]').text.squish)
          .to eq(I18n.t('views.organisations.ticket_attribute_definitions.form.required_pending_hint', locale: locale))

        get organisation_project_ticket_attribute_definitions_path(organisation, project, locale: locale)
        expect(Nokogiri::HTML(response.body).at_css('[data-required-badge=pending]').text.squish)
          .to eq(I18n.t('views.organisations.ticket_attribute_definitions.index.required_pending_badge', locale: locale))
      end
    end

    # The save button waits for a change, and a pending flag is one already.
    it 'enables the save button from the start for a pending flag only' do
      button = ->(page) { page.at_css('[data-attribute-form-target=submitButton]') }
      form = ->(page) { page.at_css('form[data-controller=attribute-form]') }

      page = edit_page
      expect(button.call(page)['disabled']).to be_present
      expect(form.call(page)['data-attribute-form-unsaved-value']).to eq('false')

      definition.update_columns(validation_rules: { 'required' => 'true' })
      page = edit_page
      expect(button.call(page)['disabled']).to be_nil
      expect(form.call(page)['data-attribute-form-unsaved-value']).to eq('true')
    end

    # The hidden "0" before the box shared its id, and the label pointed at the hidden field.
    it 'lets the deadline label point at its box' do
      definition.update_columns(field_type: 'date')

      page = edit_page
      label = page.at_css("label[for='ticket_attribute_definition_deadline']")
      expect(label).to be_present
      expect(page.css('#ticket_attribute_definition_deadline').map { |field| field['type'] }).to eq(['checkbox'])
      expect(page.css("input[name='ticket_attribute_definition[deadline]']").map { |field| field['type'] })
        .to eq(%w[hidden checkbox])
    end

    it 'sends false for an unticked box, from a field the label does not point at' do
      page = edit_page
      fields = page.css("input[name='#{box_name}']")

      expect(fields.map { |field| [field['type'], field['value']] }).to eq([%w[hidden false], %w[checkbox true]])
      expect(page.css('#ticket_attribute_definition_validation_rules_required').map { |field| field['type'] }).to eq(['checkbox'])
    end

    it 'renders both pages with each rules column stored as something other than a hash' do
      definition.update_columns(visibility_rules: ['x'], validation_rules: ['x'])

      expect(edit_page.at_css("input[type=checkbox][name='#{box_name}']")['checked']).to be_nil
      expect(badge_shown?).to be(false)
    end

    it 'shows the number rules of a column that also holds a rule of another shape' do
      definition.update_columns(validation_rules: { 'min_length' => '2', 'max_length' => ['x'] })

      expect(edit_page.at_css("input[name='ticket_attribute_definition[validation_rules][min_length]']")['value']).to eq('2')
      expect(edit_page.at_css("input[name='ticket_attribute_definition[validation_rules][max_length]']")['value']).to be_nil
    end
  end

  # A condition no form writes: shown, so the box claims no more than it asks, and kept by the
  # save unless its box is ticked.
  describe 'a stored condition' do
    let!(:kind) do
      ActsAsTenant.with_tenant(organisation) do
        create(:ticket_attribute_definition, project: project, name: 'kind', field_type: 'select',
                                             labels: { 'de' => 'Art', 'en' => 'Kind' },
                                             options: { 'allowed_values' => [{ 'value' => 'external', 'labels' => { 'de' => 'Extern', 'en' => 'External' } }] })
      end
    end
    let(:condition) { { 'attribute' => 'kind', 'value' => 'external' } }

    def condition_text(locale)
      get edit_organisation_project_ticket_attribute_definition_path(organisation, project, definition, locale: locale)
      expect(response).to have_http_status(:ok)
      Nokogiri::HTML(response.body).at_css('[data-required-condition] p')&.text&.squish
    end

    { 'de' => 'Pflicht, wenn Art = Extern', 'en' => 'Required if Kind = External' }.each do |locale, text|
      it "is shown on the form and named by the badge, in #{locale}" do
        expect(condition_text(locale)).to be_nil
        definition.update_columns(validation_rules: { 'required' => true, 'required_if' => condition })

        expect(condition_text(locale)).to eq(text)
        get organisation_project_ticket_attribute_definitions_path(organisation, project, locale: locale)
        expect(Nokogiri::HTML(response.body).at_css('[data-required-badge=conditional]').text.squish)
          .to eq(I18n.t('views.organisations.ticket_attribute_definitions.index.required_conditional_badge', locale: locale))
      end
    end

    { 'de' => 'Erst mit Haken: Pflicht, wenn Art = Extern', 'en' => 'Once ticked: required if Kind = External' }.each do |locale, text|
      it "is shown with an unticked box as what ticking it asks, in #{locale}" do
        definition.update_columns(validation_rules: { 'required' => false, 'required_if' => condition })

        expect(condition_text(locale)).to eq(text)
      end
    end

    it 'names an empty value as empty' do
      definition.update_columns(validation_rules: { 'required' => true, 'required_if' => condition.merge('value' => '') })

      expect(condition_text('de')).to eq('Pflicht, wenn Art = leer')
    end

    # The form after a refused save is drawn from the values that were refused; the removal
    # travels with it, shown and reversible: the condition with its removal box ticked.
    it 'stays removed when the save that removes it is refused' do
      definition.update_columns(validation_rules: { 'required' => true, 'required_if' => condition })

      save_field(remove_required_if: '1', labels: { de: '', en: '' },
                 validation_rules: { required: 'true', min_length: '', max_length: '' })

      expect(response).to have_http_status(:unprocessable_content)
      page = Nokogiri::HTML(response.body)
      expect(page.at_css('[data-required-condition] p').text.squish).to eq('Pflicht, wenn Art = Extern')
      box = page.at_css("input[type=checkbox][name='ticket_attribute_definition[remove_required_if]']")
      expect(box['checked']).to be_present
    end

    it 'is kept by a save and removed by its box' do
      definition.update_columns(validation_rules: { 'required' => true, 'required_if' => condition })

      save_field(validation_rules: { required: 'true', min_length: '', max_length: '' })
      expect(stored_rules['validation_rules']).to include('required_if' => condition)
      expect(ticket_takes('')).to be(true)

      save_field(remove_required_if: '1', validation_rules: { required: 'true', min_length: '', max_length: '' })
      expect(response).to redirect_to(organisation_project_ticket_attribute_definitions_path(organisation, project))
      expect(stored_rules['validation_rules']).not_to have_key('required_if')
      # nil, not '' again: an unchanged value is not checked
      expect(ticket_takes(nil)).to be(false)
    end
  end

  # An unticked checkbox sends nothing, so a required one could never be "no".
  describe 'a checkbox field' do
    def required_section(field_type)
      definition.update_columns(field_type: field_type)
      get edit_organisation_project_ticket_attribute_definition_path(organisation, project, definition)
      Nokogiri::HTML(response.body).at_css('[data-attribute-form-target=requiredSection]')
    end

    it 'offers no required box' do
      expect(required_section('text')['class'].to_s.split).not_to include('hidden')
      expect(required_section('checkbox')['class'].to_s.split).to include('hidden')
    end

    it 'is stored as not required whatever the box posts' do
      save_field(field_type: 'checkbox', validation_rules: { required: 'true', min_length: '', max_length: '' })

      expect(response).to redirect_to(organisation_project_ticket_attribute_definitions_path(organisation, project))
      expect(stored_rules['validation_rules']).to include('required' => false)
      expect(ticket_takes(nil)).to be(true)
    end
  end

  # Read as not set, the visibility rule showed the field on every ticket, and its flag made
  # every ticket need it.
  describe 'a required field whose visibility rule is of another shape' do
    before do
      definition.update_columns(visibility_rules: { 'ticket_type' => ['bug'] }, validation_rules: { 'required' => true })
    end

    %w[bug task].each do |type|
      it "asks nothing of a ticket of type #{type}" do
        changed = ActsAsTenant.with_tenant(organisation) do
          Ticket.find(ticket.id).tap { |record| record.ticket_type = type }.update(custom_attributes: { 'probe_other' => 'x' })
        end

        expect(changed).to be(true)
        expect(ticket.reload.ticket_type).to eq(type)
      end
    end

    it 'leaves the field off the ticket page' do
      get organisation_project_ticket_path(organisation, project, ticket)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include('ticket[custom_attributes][probe_field]')
    end
  end

  describe 'a rule stored in another shape' do
    before do
      definition.update_columns(visibility_rules: { 'attribute_equals' => ['x'] },
                                validation_rules: { 'required' => true, 'required_if' => ['x'] })
    end

    it 'leaves the tickets of the project writable through the model' do
      changed = ActsAsTenant.with_tenant(organisation) do
        Ticket.find(ticket.id).update(custom_attributes: { 'probe_field' => 'value' })
      end

      expect(changed).to be(true)
      expect(ticket.reload.custom_attributes).to include('probe_field' => 'value')
    end

    it 'leaves the tickets of the project writable through the ticket form' do
      patch organisation_project_ticket_path(organisation, project, ticket),
            params: { ticket: { custom_attributes: { probe_field: 'value' } } }

      expect(response).to redirect_to(organisation_project_tickets_path(organisation, project, ticket_id: ticket.id))
      expect(ticket.reload.custom_attributes).to include('probe_field' => 'value')
    end

    it 'renders the page of a ticket of the project' do
      get organisation_project_ticket_path(organisation, project, ticket)

      expect(response).to have_http_status(:ok)
    end
  end
end
