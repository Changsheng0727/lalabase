# frozen_string_literal: true

require 'rails_helper'

# What the ticket form does with the custom attributes of a saved ticket:
# * a required select of a ticket without a value starts on an empty option, so the next save
#   writes no option nobody chose; a new ticket keeps the first option preselected;
# * a save keeps the values of every field the form did not render (hidden by its rules,
#   inactive, no field any more), while a rendered field that posts nothing is removed;
# * a field whose rules were stored in another shape shows and asks as it did before.
RSpec.describe 'Ticket form: custom attributes', :ci_guard, type: :request do
  let(:organisation) { create(:organisation) }
  let(:user) { create(:user) }
  let(:project) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation) } }
  let(:frame_headers) { { 'Turbo-Frame' => 'writing_surface' } }
  let(:stream_headers) { { 'Accept' => 'text/vnd.turbo-stream.html' } }

  before do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: user, organisation: organisation, role: create(:admin_role, organisation: organisation))
    end
    sign_in user
  end

  def field(name, **attributes)
    ActsAsTenant.with_tenant(organisation) do
      create(:ticket_attribute_definition, project: project, name: name, **attributes)
    end
  end

  def ticket_with(values, **attributes)
    ActsAsTenant.with_tenant(organisation) do
      create(:ticket, project: project, organisation: organisation, creator: user, custom_attributes: values, **attributes)
    end
  end

  def edit_form(ticket)
    get edit_organisation_project_ticket_path(organisation, project, ticket), headers: frame_headers
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML.fragment(response.body).at_css('turbo-frame#writing_surface form')
  end

  def stored(ticket)
    ActsAsTenant.with_tenant(organisation) { ticket.reload.custom_attributes }
  end

  def save(ticket, values)
    patch organisation_project_ticket_path(organisation, project, ticket),
          params: { ticket: { title: 'Changed title', custom_attributes: values } }, headers: stream_headers
  end

  describe 'a required select' do
    let!(:customer) { field('customer', field_type: 'select', validation_rules: { 'required' => true }, **select_options) }
    let(:select_options) do
      { options: { 'allowed_values' => [{ 'value' => 'acme', 'labels' => { 'de' => 'Acme', 'en' => 'Acme' } },
                                        { 'value' => 'beta', 'labels' => { 'de' => 'Beta', 'en' => 'Beta' } }] } }
    end

    def select_of(form)
      form.at_css("select[name='ticket[custom_attributes][customer]']")
    end

    it 'starts on an empty option for a saved ticket without a value' do
      select = select_of(edit_form(ticket_with({})))

      expect(select['required']).to be_present
      expect(select.css('option').map { |option| option['value'] }).to eq(['', 'acme', 'beta'])
      expect(select.css('option[selected]')).to be_empty
    end

    it 'offers no empty option for a ticket with a value' do
      select = select_of(edit_form(ticket_with({ 'customer' => 'beta' })))

      expect(select.css('option').map { |option| option['value'] }).to eq(%w[acme beta])
      expect(select.at_css('option[selected]')['value']).to eq('beta')
    end

    it 'keeps the first option preselected on a new ticket' do
      get new_organisation_project_ticket_path(organisation, project), headers: frame_headers
      select = select_of(Nokogiri::HTML.fragment(response.body).at_css('turbo-frame#writing_surface form'))

      expect(select.css('option').map { |option| option['value'] }).to eq(%w[acme beta])
    end

    it 'refuses a save that sends the empty option' do
      ticket = ticket_with({})

      save(ticket, { 'customer' => '' })

      expect(ActsAsTenant.with_tenant(organisation) { ticket.reload.title }).not_to eq('Changed title')
      expect(stored(ticket)).to eq({})
    end
  end

  describe 'saving the form' do
    before do
      field('shown')
      field('flag', field_type: 'checkbox')
      field('bug_only', visibility_rules: { 'ticket_type' => 'bug' })
      field('retired', active: false)
    end

    let(:values) { { 'shown' => 'a', 'flag' => '1', 'bug_only' => 'kept', 'retired' => 'kept too', 'gone' => 'kept as well' } }

    it 'keeps the values of the fields the form did not render' do
      ticket = ticket_with(values, ticket_type: 'feature')
      names = edit_form(ticket).css('[name^="ticket[custom_attributes]"]').map { |input| input['name'] }.uniq
      expect(names).to contain_exactly('ticket[custom_attributes][shown]', 'ticket[custom_attributes][flag]')

      save(ticket, { 'shown' => 'b' })

      expect(stored(ticket)).to eq('shown' => 'b', 'bug_only' => 'kept', 'retired' => 'kept too', 'gone' => 'kept as well')
    end

    it 'removes an unticked box also when the form posts no other custom attribute' do
      ticket = ticket_with({ 'flag' => '1', 'bug_only' => 'kept' }, ticket_type: 'feature')
      ActsAsTenant.with_tenant(organisation) do
        TicketAttributeDefinition.where(project: project, name: 'shown').update_all(active: false)
      end
      expect(edit_form(ticket).css('[name^="ticket[custom_attributes]"]').map { |input| input['name'] }.uniq)
        .to eq(['ticket[custom_attributes][flag]'])

      patch organisation_project_ticket_path(organisation, project, ticket),
            params: { ticket: { title: 'Changed title' }, rendered_custom_attributes: ['', 'flag'] }, headers: stream_headers

      expect(stored(ticket)).to eq('bug_only' => 'kept')
    end

    it 'keeps them after a change of the ticket type hides a field' do
      ticket = ticket_with(values, ticket_type: 'bug')
      ActsAsTenant.with_tenant(organisation) { ticket.update!(ticket_type: 'feature') }

      save(ticket, { 'shown' => 'a', 'flag' => '1' })

      expect(stored(ticket)).to eq(values)
    end
  end

  # Which fields the form rendered is what the form says, not what the stored ticket would
  # show now: after a refused save the form is drawn from the refused values, and another
  # writer may change the ticket between the form and the save.
  describe 'the fields the form rendered' do
    before do
      field('kind')
      field('kind_x_only', visibility_rules: { 'attribute_equals' => { 'attribute' => 'kind', 'value' => 'x' } })
    end

    it 'are named by the form, also after a refused save that hides a field' do
      ticket = ticket_with({ 'kind' => 'x', 'kind_x_only' => 'keep' })
      names = ->(form) { form.css("input[name='rendered_custom_attributes[]']").map { |input| input['value'] }.compact_blank }
      expect(names.call(edit_form(ticket))).to contain_exactly('kind', 'kind_x_only')

      patch organisation_project_ticket_path(organisation, project, ticket),
            params: { ticket: { title: '', custom_attributes: { 'kind' => 'y' } } }, headers: stream_headers

      form = Nokogiri::HTML.fragment(response.body).at_css('form')
      expect(names.call(form)).to eq(['kind'])
    end

    it 'decide what a save keeps' do
      ticket = ticket_with({ 'kind' => 'x', 'kind_x_only' => 'keep' })

      patch organisation_project_ticket_path(organisation, project, ticket),
            params: { ticket: { title: 'Changed title', custom_attributes: { 'kind' => 'x' } },
                      rendered_custom_attributes: ['', 'kind'] }, headers: stream_headers

      expect(stored(ticket)).to eq('kind' => 'x', 'kind_x_only' => 'keep')
    end
  end

  # Before the rules had a checked shape, such a field showed on every ticket and was required.
  describe 'a field whose rules were stored in another shape' do
    let!(:legacy) do
      field('legacy').tap do |definition|
        definition.update_columns(visibility_rules: { 'attribute_equals' => {} },
                                  validation_rules: { 'required' => true, 'required_if' => {} })
      end
    end

    it 'stays on the form and keeps its value' do
      ticket = ticket_with({ 'legacy' => 'L' })
      expect(edit_form(ticket).at_css("[name='ticket[custom_attributes][legacy]']")).to be_present

      save(ticket, { 'legacy' => 'M' })

      expect(stored(ticket)).to eq('legacy' => 'M')
    end

    it 'is still required' do
      ticket = ticket_with({ 'legacy' => 'L' })

      save(ticket, { 'legacy' => '' })

      expect(stored(ticket)).to eq('legacy' => 'L')
      expect(legacy.reload.strictly_required?).to be(true)
    end
  end
end
