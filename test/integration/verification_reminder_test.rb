require "test_helper"
require_relative "../support/marketplace_test_factory"

class VerificationReminderTest < ActionDispatch::IntegrationTest
  include MarketplaceTestFactory
  include ActionMailer::TestHelper

  test "opening the reminder is safe and confirming it prevents the scheduled cleanup" do
    account = create_marketplace_account(prefix: "reminder-confirm", verified: false, email_verified: false)
    user = account.user
    uuid = SecureRandom.uuid
    account.profile.update!(directory_profile_id: uuid, directory_name: user.full_name, directory_email: user.email_address,
      directory_profile_url: "https://www.advocaat.be/nl/zoek-een-advocaat/advocaat/#{uuid}", directory_checked_at: Time.current)
    travel 24.days
    assert_emails(1) { VerificationReminderJob.perform_now(user.id) }
    link = ActionMailer::Base.deliveries.last.text_part.body.decoded.lines.find { |line| line.include?("/email-verification/") }.strip
    get URI(link).request_uri
    assert_response :success
    assert_not user.reload.email_verified?
    form = css_select("form[action*='/email-verification/']").sole
    post form["action"]
    assert_response :redirect
    assert user.reload.email_verified?
    assert user.marketplace_verified?
    travel 8.days
    Retention::Cleanup.new(dry_run: false).call
    assert User.exists?(user.id)
  end
end
