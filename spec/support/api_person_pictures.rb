# frozen_string_literal: true

# Helpers for the picture of a person in /api/v1 (Api::V1::PersonRef, API 1.27.0).
module ApiPersonPictures
  PICTURE_FILE = 'spec/fixtures/files/test_avatar.png'

  # Gives `user` a stored profile picture, as the profile form stores one. => user
  def give_picture(user)
    Prosopite.pause do
      user.avatar.attach(io: Rails.root.join(PICTURE_FILE).open, filename: 'avatar.png', content_type: 'image/png')
      user.save!
    end
    user
  end

  # An answer without the `picture` of its people: the shape the MCP tools hand out,
  # for a spec that holds REST against MCP.
  def without_pictures(value)
    case value
    when Hash then value.except('picture', :picture).transform_values { |inner| without_pictures(inner) }
    when Array then value.map { |inner| without_pictures(inner) }
    else value
    end
  end

  # Every `picture` in an answer, at any depth.
  def pictures_in(value)
    case value
    when Hash then (value.key?('picture') ? [value['picture']] : []) + value.values.flat_map { |inner| pictures_in(inner) }
    when Array then value.flat_map { |inner| pictures_in(inner) }
    else []
    end
  end

  # The picture of a REST answer for `user`: a signed address of its :thumb and a version.
  def expect_picture_of(picture, user)
    expect(picture.keys).to contain_exactly('url', 'version')
    expect(picture['url']).to start_with('http://www.example.com/rails/active_storage/representations/proxy/')
    expect(picture['url']).to end_with('/avatar.png')
    expect(picture['version']).to match(/\A\h{#{Api::V1::PersonRef::VERSION_LENGTH}}\z/)
    expect(picture['version']).to eq(version_of(user))
  end

  # The version the API names for the picture of `user`, nil without one.
  def version_of(user)
    ActiveStorage::Current.set(url_options: { host: 'www.example.com', protocol: 'http' }) do
      Api::V1::PersonRef.with_pictures.picture(user)&.dig(:version)
    end
  end
end

RSpec.configure do |config|
  config.include ApiPersonPictures, type: :request
  config.include ApiPersonPictures, file_path: %r{spec/(services/api|architecture)/}
end
