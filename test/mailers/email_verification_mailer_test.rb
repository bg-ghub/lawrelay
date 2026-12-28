require "test_helper"

class EmailVerificationMailerTest < ActionMailer::TestCase
  test "sends a localized expiring verification link" do
    user = users(:two)
    user.update!(locale: "nl", email_verified_at: nil)

    email = EmailVerificationMailer.verify(user)

    assert_equal [ user.email_address ], email.to
    assert_equal "Bevestig uw LawRelay-e-mailadres", email.subject
    assert_match %r{/nl/email-verification/}, email.body.encoded
    [ email.html_part, email.text_part ].each do |part|
      assert_includes part.body.decoded, "Geachte Mr. #{user.last_name},"
    end
  end

  test "Dutch administrator mail uses the full name without a lawyer title" do
    user = users(:two)
    user.update!(locale: "nl", system_role: "admin", email_verified_at: nil)

    email = EmailVerificationMailer.verify(user)

    [ email.html_part, email.text_part ].each do |part|
      assert_includes part.body.decoded, "Geachte #{user.full_name},"
      assert_not_includes part.body.decoded, "Geachte Mr."
    end
  end

  test "reminder shows the deletion date, confirmation link and manual support in each recipient language" do
    user = users(:two)
    user.update!(email_verified_at: nil, email_address: "recipient@advocaat.be", last_name: "Van den Berg")
    deletion_on = Date.new(2027, 3, 29)

    User::LOCALES.each do |locale|
      user.update!(locale:)
      email = I18n.with_locale(:fr) { EmailVerificationMailer.reminder(user, deletion_on).message }
      assert_equal [ user.email_address ], email.to
      assert_equal I18n.t!("auth.mailers.email_verification.reminder.subject", locale:, fallback: false), email.subject
      html = Nokogiri::HTML(email.html_part.body.decoded)
      confirmation = html.at_css('a[href*="/email-verification/"]')["href"]
      assert_includes confirmation, "/#{locale}/email-verification/"
      assert_equal user, User.find_by_email_verification_token!(URI(confirmation).path.split("/").last)
      assert_includes email.text_part.body.decoded, confirmation
      assert_equal "mailto:support@lawrelay.be", html.at_css("a[href^='mailto:']")["href"]
      [ html.text, email.text_part.body.decoded ].each do |body|
        assert_includes body, I18n.t("lawyer_titles.salutation", name: user.last_name, locale:)
        assert_includes body, I18n.l(deletion_on, format: :long, locale:)
        assert_includes body, I18n.t!("auth.mailers.email_verification.reminder.expiry", locale:, fallback: false)
        assert_includes body, "72"
        assert_includes body, user.email_address
        assert_includes body, "support@lawrelay.be"
        assert_no_match(/translation missing|%\{/, body)
      end
    end
  end

  test "reminder issues a fresh 72-hour token after the original confirmation expires" do
    user = users(:two)
    user.update!(email_verified_at: nil)
    original = user.email_verification_token
    travel 23.days
    email = EmailVerificationMailer.reminder(user, Date.current + 7.days)
    url = Nokogiri::HTML(email.html_part.body.decoded).at_css('a[href*="/email-verification/"]')["href"]
    token = URI(url).path.split("/").last
    assert_raises(ActiveSupport::MessageVerifier::InvalidSignature) { User.find_by_email_verification_token!(original) }
    travel 72.hours - 1.minute
    assert_equal user, User.find_by_email_verification_token!(token)
    travel 2.minutes
    assert_raises(ActiveSupport::MessageVerifier::InvalidSignature) { User.find_by_email_verification_token!(token) }
  end
end
