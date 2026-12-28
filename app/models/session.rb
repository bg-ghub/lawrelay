class Session < ApplicationRecord
  LIFETIME = 30.days
  ADMIN_LIFETIME = 15.minutes
  ACTIVITY_WRITE_INTERVAL = 15.minutes
  ADMIN_MFA_LIFETIME = ADMIN_LIFETIME

  belongs_to :user

  before_validation :set_expiry, on: :create
  after_create :preserve_registration_activity

  validates :expires_at, presence: true

  def expired?(at: Time.current)
    expires_at <= at ||
      (user&.system_admin? && created_at.present? && created_at <= ADMIN_LIFETIME.ago(at))
  end

  def record_activity!(at: Time.current)
    return if last_seen_at.present? && last_seen_at > ACTIVITY_WRITE_INTERVAL.ago

    preserve_registration_activity if update_columns(last_seen_at: at, updated_at: at)
  end

  def admin_mfa_verified?(at: Time.current)
    !expired?(at:) && admin_mfa_verified_at.present? && admin_mfa_verified_at > ADMIN_MFA_LIFETIME.ago(at)
  end

  def mark_admin_mfa_verified!(at: Time.current)
    update_columns(admin_mfa_verified_at: at, admin_mfa_challenged_at: at, updated_at: at)
  end

  def two_factor_verified?
    two_factor_verified_at.present? &&
      (!user.two_factor_enabled? || two_factor_verified_at >= user.two_factor_enabled_at)
  end

  def mark_two_factor_verified!(at: Time.current)
    update_columns(two_factor_verified_at: at, updated_at: at)
  end

  private

  # A logout or the daily session purge must not move an unconfirmed
  # registration's reminder and deletion dates back to the original signup.
  def preserve_registration_activity
    return if user.system_admin? || user.email_verified?

    changed = User.where(id: user_id, system_role: "member", erased_at: nil, email_verified_at: nil)
      .where("updated_at < ?", last_seen_at).update_all(updated_at: last_seen_at)
    user.reload if changed.positive? && !user.has_changes_to_save?
  end

  def set_expiry
    self.expires_at ||= (user&.system_admin? ? ADMIN_LIFETIME : LIFETIME).from_now
    self.last_seen_at ||= Time.current
  end
end
