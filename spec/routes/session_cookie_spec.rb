require 'spec_helper'

RSpec.describe 'Session cookie attributes' do
  it 'marks the session cookie HttpOnly and SameSite=Lax' do
    get '/api/auth/me'
    # /api/auth/me may also send the v7cms_admin marker, so look at the session line only.
    cookie = Array(last_response.headers['Set-Cookie']).join("\n").split("\n").grep(/\Arack\.session=/).first
    expect(cookie).to include('rack.session=')
    expect(cookie).to match(/httponly/i)
    expect(cookie).to match(/samesite=lax/i)
  end

  it 'does not require Secure outside production so local HTTP development works' do
    get '/api/auth/me'
    expect(Array(last_response.headers['Set-Cookie']).join("\n")).not_to match(/;\s*secure/i)
  end
end
