class EmailVerificationMailer < ApplicationMailer
  self.delivery_job = EmailVerificationDeliveryJob

  def verify(user)
    build_verification(user, "auth.mailers.email_verification.subject")
  end

  def reminder(user, deletion_on)
    @deletion_on = deletion_on
    @support_email = "support@lawrelay.be"
    build_verification(user, "auth.mailers.email_verification.reminder.subject")
  end

  private

  def build_verification(user, subject_key)
    @user = user
    @verification_url = email_verification_url(
      token: user.email_verification_token,
      locale: user.locale,
      **SiteHosts.account_url_options(user)
    )

    I18n.with_locale(user.locale) do
      mail(to: user.email_address, subject: t(subject_key))
    end
  end
end
