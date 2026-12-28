class VerificationReminderJob < ApplicationJob
  ACTION = "registration.verification_reminder".freeze
  MAX_ATTEMPTS = 3
  CLAIM_LEASE = 5.minutes

  queue_as :default
  retry_on Onboarding::MailTransport::TemporaryFailure, wait: 1.minute, attempts: MAX_ATTEMPTS

  def self.enqueue_due(now: Time.current)
    Retention::UnverifiedRegistration.candidates(now:, inactive_for: Retention::Policy::VERIFICATION_REMINDER)
      .where(suspended_at: nil).find_each do |user|
        registration = Retention::UnverifiedRegistration.new(user, now:)
        next unless registration.reminder_due?
        next unless available?(last_attempt(user, registration), now:)

        perform_later(user.id)
      end
  end

  def perform(user_id)
    user = User.find_by(id: user_id)
    return unless user

    event, deletion_on = claim(user)
    return unless event

    delivery = EmailVerificationMailer.reminder(user, deletion_on)
    delivery.message.message_id = "verification-reminder-#{event.id}@lawrelay.be"
    delivery.deliver_now
    finish(event, "sent")
  rescue Onboarding::MailTransport::TemporaryFailure
    finish(event, "retryable")
    raise
  rescue Onboarding::MailTransport::Rejected
    finish(event, "rejected")
    raise
  end

  # A new period of inactivity can start after a correction or a return visit.
  # Keep the delivery receipt separate from User so it cannot reset retention.
  def self.last_attempt(user, registration)
    AuditEvent.where(auditable: user, action: ACTION).where("created_at > ?", registration.last_activity_at).order(:id).last
  end

  def self.available?(event, now:)
    return true unless event
    return false if event.metadata["attempts"].to_i >= MAX_ATTEMPTS

    event.metadata["status"] == "retryable" ||
      (event.metadata["status"] == "sending" && event.metadata["claimed_at"].to_i <= (now - CLAIM_LEASE).to_i)
  end

  private

  def claim(user)
    user.with_lock do
      now = Time.current
      registration = Retention::UnverifiedRegistration.new(user, now:)
      next unless registration.reminder_due?

      event = self.class.last_attempt(user, registration)
      next unless self.class.available?(event, now:)

      event ||= AuditEvent.new(auditable: user, action: ACTION)
      event.update!(metadata: { "status" => "sending", "attempts" => event.metadata["attempts"].to_i + 1,
        "claimed_at" => now.to_i })
      [ event, registration.deletion_on ]
    end
  rescue ActiveRecord::RecordNotFound
    nil
  end

  def finish(event, status)
    attempt = event.metadata.fetch("attempts")
    event.with_lock do
      next unless event.metadata["attempts"] == attempt && event.metadata["status"] == "sending"

      event.update!(metadata: { "status" => status, "attempts" => attempt })
    end
  end
end
