module Retention
  # Apply the same inactivity clock and protections at warning time and at cleanup.
  class UnverifiedRegistration
    def self.candidates(now:, inactive_for: Policy::UNVERIFIED_REGISTRATION)
      User.where(system_role: "member", email_verified_at: nil, erased_at: nil,
        deletion_requested_at: nil, deletion_scheduled_at: nil, deletion_request_id: nil)
        .where(updated_at: ..Policy.before(inactive_for, now:))
    end

    def initialize(user, now: Time.current)
      @user = user
      @now = now
    end

    def expired?
      last_activity_at <= Policy.before(Policy::UNVERIFIED_REGISTRATION, now: @now) && removable?
    end

    def reminder_due?
      return false unless user.active? && user.email_verification_required?
      return false if user.lawyer_profile&.verification_status.in?(%w[rejected suspended]) || user.lawyer_profile&.email_review_status == "rejected"
      return false if firm&.verification_status.in?(%w[rejected suspended])
      return false if last_activity_at > Policy.before(Policy::VERIFICATION_REMINDER, now: @now)
      return false if last_activity_at <= Policy.before(Policy::UNVERIFIED_REGISTRATION, now: @now)

      removable?
    end

    def last_activity_at
      @last_activity_at ||= [ user.updated_at, user.lawyer_profile&.updated_at, user.sessions.maximum(:last_seen_at) ].compact.max
    end

    def deletion_on
      # Match the first daily retention_cleanup run at or after 30 days.
      deadline = last_activity_at.in_time_zone + Policy::UNVERIFIED_REGISTRATION
      deadline <= deadline.change(hour: 3, min: 45) ? deadline.to_date : deadline.to_date.tomorrow
    end

    def audits
      records = [ user, user.lawyer_profile, firm, firm.billing_account ].compact
      records.reduce(AuditEvent.where(actor_user: user).or(AuditEvent.where(firm: firm))) do |scope, record|
        scope.or(AuditEvent.where(auditable: record))
      end
    end

    private

    attr_reader :user

    def removable?
      return false unless user.system_role == "member" && user.email_verified_at.nil? && user.erased_at.nil?
      return false if user.deletion_pending? || user.lawyer_profile&.manual_activation_valid?
      return false if user.lawyer_profile&.verified_at || user.firms.where.not(verified_at: nil).exists?
      return false if Protection.held?(user, now: @now)
      return false if user.created_assignments.exists? || user.proposals.exists? || user.privacy_requests.exists? || user.submitted_reports.exists?
      return false unless firm && firm.users.where.not(id: user.id).none?
      return false if firm.assignments.exists? || Proposal.where(firm: firm).exists?

      account = firm.billing_account
      return false if account && (!account.subscriptions.empty? || !account.billing_payments.empty? || !account.invoices.empty? || account.provider_customer_id.present?)

      audits.all? { |event| event.actor_user_id.blank? || event.actor_user_id == user.id }
    end

    def firm
      @firm ||= begin
        memberships = user.memberships.includes(:firm).to_a
        memberships.first.firm if memberships.one?
      end
    end
  end
end
