module Foreman::Controller::ApiSmartProxyAuth
  extend ActiveSupport::Concern
  include Foreman::Controller::SmartProxyAuth

  included do
    class_attribute :smart_proxy_access_rules, default: {}
    attr_reader :detected_proxy
  end

  class_methods do
    # Declare proxy access without replacing the normal user authentication callbacks.
    def allow_smart_proxy_access(actions, features: nil)
      rules = Array(actions).index_with { { features: features } }.transform_keys(&:to_s)
      self.smart_proxy_access_rules = smart_proxy_access_rules.merge(rules)
    end
  end

  private

  def authenticate_registered_smart_proxy
    @smart_proxy_authenticated_request = false
    rules = Foreman::Plugin.smart_proxy_access_for(controller_path, action_name)
    rules += [self.class.smart_proxy_access_rules[action_name]].compact
    return if rules.empty?

    @smart_proxy_authenticated_request = rules.any? do |rule|
      features = rule[:features]
      features = features.call if features.respond_to?(:call)
      proxies = features.blank? ? SmartProxy.unscoped.all : SmartProxy.unscoped.with_features(*features)
      !Setting[:restrict_registered_smart_proxies] || auth_smart_proxy(proxies)
    end
    set_admin_user if smart_proxy_authenticated_request?
  end

  def smart_proxy_authenticated_request?
    !!@smart_proxy_authenticated_request
  end
end
