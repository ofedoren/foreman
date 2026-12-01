require 'test_helper'

class SmartProxyAccessTest < ActiveSupport::TestCase
  setup do
    @plugin = Foreman::Plugin.register(:proxy_registration_test) {}
  end

  teardown do
    Foreman::Plugin.unregister(:proxy_registration_test)
  end

  test 'registration does not load the target controller or evaluate features' do
    features = -> { raise 'features must only be evaluated during a request' }
    @plugin.allow_smart_proxy_access 'unloaded/api/controller', actions: [:index, :show], features: features

    assert_equal [features], Foreman::Plugin.smart_proxy_access_for('unloaded/api/controller', 'index').pluck(:features)
    assert_empty Foreman::Plugin.smart_proxy_access_for('unloaded/api/controller', 'destroy')
    assert_empty Foreman::Plugin.smart_proxy_access_for('other/api/controller', 'index')
  end

  test 'unregistering a plugin removes its proxy access policy' do
    @plugin.allow_smart_proxy_access 'unloaded/api/controller', actions: :index
    Foreman::Plugin.unregister(:proxy_registration_test)

    assert_empty Foreman::Plugin.smart_proxy_access_for('unloaded/api/controller', 'index')
  end
end
