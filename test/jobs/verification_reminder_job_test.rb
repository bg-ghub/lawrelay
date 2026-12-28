require "test_helper"
require_relative "../support/marketplace_test_factory"

class VerificationReminderJobTest < ActiveJob::TestCase
  include ActionMailer::TestHelper
  include MarketplaceTestFactory

  setup do
    travel_to Time.zone.local(2027, 3, 25, 3, 45)
    @account = registration("reminder")
    @user = @account.user
    ActionMailer::Base.deliveries.clear
  end

  teardown { ActionMailer::Base.deliveries.clear }

  test "daily cleanup sends once seven calendar days before removal, even across daylight saving" do
    activity = @user.updated_at
    travel_to 1.day.ago
    assert_no_enqueued_jobs(only: VerificationReminderJob) { RetentionCleanupJob.perform_now }
    travel 1.day
    assert_enqueued_with(job: VerificationReminderJob, args: [ @user.id ]) { RetentionCleanupJob.perform_now }
    assert_emails(1) { perform_enqueued_jobs(only: VerificationReminderJob) }
    mail = ActionMailer::Base.deliveries.last
    assert_equal [ @user.email_address ], mail.to
    assert_includes mail.text_part.body.decoded, I18n.l(Date.new(2027, 4, 1), format: :long, locale: :en)
    assert_equal activity, @user.reload.updated_at
    assert_equal({ "status" => "sent", "attempts" => 1 }, receipt.metadata)
    assert_no_emails { VerificationReminderJob.perform_now(@user.id) }
    travel 6.days
    assert_no_enqueued_jobs(only: VerificationReminderJob) { RetentionCleanupJob.perform_now }
    assert User.exists?(@user.id)
    travel 1.day
    assert_no_enqueued_jobs(only: VerificationReminderJob) { RetentionCleanupJob.perform_now }
    assert_not User.exists?(@user.id)
    assert_nil receipt
  end

  test "recent changes and session activity postpone the warning and a new activity period can qualify again" do
    @account.profile.update_columns(updated_at: 21.days.ago)
    @user.sessions.create!(last_seen_at: 20.days.ago)
    assert_no_enqueued_jobs { VerificationReminderJob.enqueue_due }
    travel 2.days
    assert_no_enqueued_jobs { VerificationReminderJob.enqueue_due }
    travel 1.day
    assert_emails(1) { VerificationReminderJob.perform_now(@user.id) }
    @user.update!(email_address: "changed@example.test")
    assert_no_emails { VerificationReminderJob.perform_now(@user.id) }
    travel 23.days
    assert_emails(1) { VerificationReminderJob.perform_now(@user.id) }
    assert_equal [ "changed@example.test" ], ActionMailer::Base.deliveries.last.to
  end

  test "a missed sweep catches up with the actual scheduled date and never emails expired registrations" do
    @account.profile.update_columns(updated_at: 23.days.ago + 1.hour)
    assert_no_enqueued_jobs { VerificationReminderJob.enqueue_due }
    travel 3.days
    perform_enqueued_jobs { VerificationReminderJob.enqueue_due }
    assert_equal 1, ActionMailer::Base.deliveries.size
    expected = I18n.l(Date.new(2027, 4, 2), format: :long, locale: :en)
    assert_includes ActionMailer::Base.deliveries.last.text_part.body.decoded, expected
    expired = registration("expired", age: 30.days)
    assert_no_emails { VerificationReminderJob.perform_now(expired.user.id) }
    assert_no_enqueued_jobs { VerificationReminderJob.enqueue_due }
  end

  test "delivery rechecks the recipient after queueing and discards a removed registration" do
    assert_enqueued_with(job: VerificationReminderJob) { VerificationReminderJob.enqueue_due }
    @user.update!(email_verified_at: Time.current)
    assert_no_emails { perform_enqueued_jobs }
    assert_nil receipt
    assert_no_emails { VerificationReminderJob.perform_now(-1) }
  end

  test "expiring a session preserves the last visit and the full warning window" do
    session = @user.sessions.create!(expires_at: 20.days.from_now)
    travel 10.days
    session.record_activity!
    travel 10.days
    Session.where(expires_at: ..Time.current).delete_all
    assert_not Session.exists?(session.id)
    assert_no_enqueued_jobs(only: VerificationReminderJob) { RetentionCleanupJob.perform_now }
    assert User.exists?(@user.id)
    travel 13.days
    perform_enqueued_jobs(only: VerificationReminderJob) { RetentionCleanupJob.perform_now }
    assert_equal 1, ActionMailer::Base.deliveries.size
    travel 7.days
    RetentionCleanupJob.perform_now
    assert_not User.exists?(@user.id)
  end

  test "a short sign-in survives logout for retention and verified accounts are untouched" do
    @user.sessions.create!.destroy!
    assert_equal Time.current, @user.reload.updated_at
    assert_no_emails { VerificationReminderJob.perform_now(@user.id) }
    @user.update!(email_verified_at: Time.current)
    before = @user.reload.updated_at
    travel 1.day
    session = @user.sessions.create!
    travel 1.hour
    session.record_activity!
    assert_equal before, @user.reload.updated_at
  end

  test "established, protected, active, manually approved or blocked accounts get no reminders" do
    @user.update_columns(email_verified_at: 20.days.ago)
    registration("suspended").user.update_columns(suspended_at: 24.days.ago)
    registration("erased").user.update_columns(erased_at: 24.days.ago)
    registration("closing").user.update_columns(deletion_requested_at: 25.days.ago)
    registration("established").firm.update_columns(verified_at: 40.days.ago)
    registration("admitted").profile.update_columns(verified_at: 40.days.ago)
    registration("declined").profile.update_columns(verification_status: "rejected")
    registration("refused").profile.update_columns(email_review_status: "rejected")
    registration("blocked").firm.update_columns(verification_status: "suspended")
    registration("recent").user.update_columns(updated_at: 22.days.ago)
    registration("protected").user.privacy_requests.create!(kind: "access_export", details: "Pending")
    registration("shared").firm.memberships.create!(user: users(:one), role: "owner")
    create_assignment_for(registration("working"))
    admin = registration("operator").user
    admin.update_columns(system_role: "admin")
    manual = registration("manual")
    uuid = SecureRandom.uuid
    manual.profile.update_columns(directory_profile_id: uuid,
      directory_profile_url: "https://www.advocaat.be/nl/zoek-een-advocaat/advocaat/#{uuid}",
      directory_checked_at: 25.days.ago, directory_email: manual.user.email_address, directory_name: manual.user.full_name)
    manual.profile.update_columns(manual_activation_approved_at: 24.days.ago, manual_activation_approved_by_user_id: admin.id,
      manual_activation_identity_digest: manual.profile.email_review_current_identity_digest)
    assert manual.profile.manual_activation_valid?
    assert_no_enqueued_jobs(only: VerificationReminderJob) { VerificationReminderJob.enqueue_due }
  end

  test "a concurrent claim suppresses duplicates and an abandoned claim can recover" do
    event = AuditEvent.create!(auditable: @user, action: VerificationReminderJob::ACTION,
      metadata: { status: "sending", attempts: 1, claimed_at: Time.current.to_i })
    assert_no_emails { VerificationReminderJob.perform_now(@user.id) }
    travel 6.minutes
    assert_emails(1) { VerificationReminderJob.perform_now(@user.id) }
    assert_equal event.id, receipt.id
    assert_equal({ "status" => "sent", "attempts" => 2 }, receipt.metadata)
  end

  test "transient failures retry with a fresh eligibility check and the same receipt" do
    with_failure(Onboarding::MailTransport::TemporaryFailure) do
      assert_enqueued_with(job: VerificationReminderJob, args: [ @user.id ]) { VerificationReminderJob.perform_now(@user.id) }
    end
    first = receipt.id
    assert_emails(1) { perform_enqueued_jobs }
    assert_equal first, receipt.id
    assert_equal({ "status" => "sent", "attempts" => 2 }, receipt.metadata)
    assert_no_enqueued_jobs { VerificationReminderJob.enqueue_due }
  end

  test "permanent rejection cannot trigger daily resends" do
    with_failure(Onboarding::MailTransport::Rejected) do
      assert_no_enqueued_jobs do
        assert_raises(Onboarding::MailTransport::Rejected) { VerificationReminderJob.perform_now(@user.id) }
      end
    end
    travel 1.day
    assert_equal "rejected", receipt.metadata["status"]
    assert_no_enqueued_jobs { VerificationReminderJob.enqueue_due }
    assert_no_emails { VerificationReminderJob.perform_now(@user.id) }
  end

  private

  def registration(prefix, age: 23.days)
    account = create_marketplace_account(prefix:, verified: false, email_verified: false)
    [ account.user, account.profile ].each { |record| record.update_columns(created_at: age.ago, updated_at: age.ago) }
    account
  end

  def receipt
    AuditEvent.where(auditable: @user, action: VerificationReminderJob::ACTION).order(:id).last
  end

  def with_failure(error)
    original = Mail::TestMailer.instance_method(:deliver!)
    Mail::TestMailer.define_method(:deliver!) { |_message| raise error }
    yield
  ensure
    Mail::TestMailer.define_method(:deliver!, original)
  end
end
