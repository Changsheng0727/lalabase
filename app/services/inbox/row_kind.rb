# frozen_string_literal: true

# The kind icon of a row of the inbox list: what the row is about (a conversation, a
# ticket, a note ...), one Bootstrap icon before its title.
# Entry point: icon
#
# The one owner of that map. Decided by the row's notifiable_type, and for a row that
# reports ONE event of a project by the object the payload names
# (Inbox::ActivityLine::OBJECT_NAME_KEYS: a new note, a new document, a meeting); a row
# that bundles events of a project is about the project. Nothing is loaded: the type and
# the payload are columns of the row, so the list asks this once per row for free, above
# the organisations too, where a read of the subject raises. A type without an entry gets
# the neutral bell. Never about the row's state (read, unread) or an action.
module Inbox
  class RowKind
    ICONS = {
      Notification::CONVERSATION_TYPE => 'bi-chat',
      'Ticket' => 'bi-hash',
      'Note' => 'bi-journal-text',
      'Document' => 'bi-file-earmark-text',
      'Meeting' => 'bi-camera-video',
      'TimeSession' => 'bi-clock',
      'TimeSessionGroup' => 'bi-clock',
      'Project' => 'bi-folder'
    }.freeze
    DEFAULT_ICON = 'bi-bell'

    # The parameter of a project event that names its object, and that object's type.
    PROJECT_OBJECTS = {
      'note_title' => 'Note',
      'document_title' => 'Document',
      'meeting_title' => 'Meeting',
      'ticket_title' => 'Ticket'
    }.freeze

    # single: the row stands for one event (no bundle in the list, no group in the row).
    def self.icon(notification, single: false)
      type = notification.notifiable_type
      type = project_object(notification) || type if single && type == 'Project'
      ICONS.fetch(type, DEFAULT_ICON)
    end

    def self.project_object(notification)
      parameters = notification.payload.is_a?(Hash) ? notification.payload['parameters'] : nil
      return unless parameters.is_a?(Hash)

      PROJECT_OBJECTS.find { |key, _type| parameters[key].present? }&.last
    end
    private_class_method :project_object
  end
end
