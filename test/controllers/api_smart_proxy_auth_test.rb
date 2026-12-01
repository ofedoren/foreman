require 'test_helper'

class ApiSmartProxyAuthenticationTest < ActionController::TestCase
  tests Api::V2::ConfigReportsController

  setup do
    @forgery_protection = ActionController::Base.allow_forgery_protection
    Foreman::Plugin.register :proxy_authentication_test do
      allow_smart_proxy_access 'api/v2/config_reports', actions: :index, features: -> { ['iop'] }
    end
    Setting[:restrict_registered_smart_proxies] = true
    User.current = nil
    reset_api_credentials
    @controller.stubs(:auth_smart_proxy).returns(false)
  end

  teardown do
    Foreman::Plugin.unregister(:proxy_authentication_test)
    ActionController::Base.allow_forgery_protection = @forgery_protection
  end

  test 'missing credentials use normal API authentication' do
    get :index

    assert_response :unauthorized
    assert_template 'api/v2/errors/unauthorized'
  end

  test 'invalid credentials use normal API authentication' do
    set_basic_auth(users(:apiadmin), 'incorrect-password')
    get :index

    assert_response :unauthorized
    assert_template 'api/v2/errors/unauthorized'
  end

  test 'valid credentials use normal API authentication' do
    set_basic_auth(users(:apiadmin), 'secret')
    get :index

    assert_response :success
    assert_equal users(:apiadmin).id, session[:user]
  end

  test 'valid sessions use normal API authentication and renew activity' do
    get :index, session: { user: users(:apiadmin).id, expires_at: 30.seconds.from_now.to_i }

    assert_response :success
    assert_equal users(:apiadmin).id, session[:user]
    assert_operator session[:expires_at], :>, 30.seconds.from_now.to_i
  end

  test 'expired sessions stop before permissions and activity renewal' do
    @controller.expects(:authorized).never
    @controller.expects(:set_taxonomy).never
    @controller.expects(:update_activity_time).never

    get :index, session: { user: users(:apiadmin).id, expires_at: 5.minutes.ago.to_i }

    assert_response :unauthorized
    assert_nil session[:user]
    assert_nil session[:expires_at]
  end

  test 'authenticated users without permission still receive forbidden' do
    expires_at = 1.minute.from_now.to_i
    @controller.stubs(:authorized).returns(false)
    @controller.expects(:update_activity_time).never

    get :index, session: { user: users(:apiadmin).id, expires_at: expires_at }

    assert_response :forbidden
    assert_equal expires_at, session[:expires_at]
  end

  test 'registered proxies bypass user callbacks and expired user cookies' do
    @controller.stubs(:auth_smart_proxy).returns(true)
    @controller.expects(:authenticate).never
    @controller.expects(:session_expiry).never
    @controller.expects(:set_taxonomy).never
    @controller.expects(:authorized).never
    @controller.expects(:update_activity_time).never

    get :index, session: { user: users(:apiadmin).id, expires_at: 5.minutes.ago.to_i }

    assert_response :success
  end

  test 'proxy feature restrictions are evaluated for the request' do
    proxies = SmartProxy.unscoped.with_features('iop')
    @controller.expects(:auth_smart_proxy).with(proxies).returns(true)

    get :index

    assert_response :success
  end

  test 'proxy authentication is limited to registered actions' do
    @controller.expects(:auth_smart_proxy).never

    get :last

    assert_response :unauthorized
  end

  test 'user sessions retain CSRF protection on proxy enabled actions' do
    ActionController::Base.allow_forgery_protection = true

    post :create, session: { user: users(:apiadmin).id, expires_at: 1.minute.from_now.to_i }

    assert_response :unauthorized
  end

  test 'API authenticated sessions do not require a CSRF token' do
    ActionController::Base.allow_forgery_protection = true
    @controller.expects(:verify_authenticity_token).never

    post :create, params: { config_report: read_json_fixture('reports/empty.json') },
      session: { user: users(:apiadmin).id, expires_at: 1.minute.from_now.to_i, api_authenticated_session: true }

    assert_response :created
    assert_equal users(:apiadmin).id, session[:user]
  end

  test 'browser sessions with a CSRF token can use proxy enabled actions' do
    ActionController::Base.allow_forgery_protection = true
    token = @controller.send(:form_authenticity_token)
    request.headers['X-CSRF-Token'] = token

    post :create, params: { config_report: read_json_fixture('reports/empty.json') },
      session: { user: users(:apiadmin).id, expires_at: 1.minute.from_now.to_i }

    assert_response :created
  end

  test 'registered proxies do not require a user CSRF token' do
    ActionController::Base.allow_forgery_protection = true
    @controller.stubs(:auth_smart_proxy).returns(true)
    @controller.expects(:verify_authenticity_token).never

    post :create, params: { config_report: read_json_fixture('reports/empty.json') },
      session: { user: users(:apiadmin).id, expires_at: 5.minutes.ago.to_i }

    assert_response :success
  end
end

class Api::LegacySmartProxyAuthController < Api::V2::BaseController
  add_smart_proxy_filters :index, features: ['iop']

  def index
    render plain: 'authenticated'
  end
end

class LegacySmartProxyAuthApiTest < ActionController::TestCase
  tests Api::LegacySmartProxyAuthController

  setup do
    @routes = ActionDispatch::Routing::RouteSet.new
    @routes.draw { get 'legacy_smart_proxy_auth', to: 'api/legacy_smart_proxy_auth#index' }
    User.current = nil
    reset_api_credentials
    Setting[:restrict_registered_smart_proxies] = true
    @controller.stubs(:auth_smart_proxy).returns(false)
  end

  test 'legacy declarations use normal API authentication for valid credentials' do
    set_basic_auth(users(:apiadmin), 'secret')
    @controller.expects(:require_smart_proxy_or_login).never

    get :index

    assert_response :success
    assert_equal users(:apiadmin).id, session[:user]
  end

  test 'legacy declarations return unauthorized when credentials are missing' do
    get :index

    assert_response :unauthorized
    assert_template 'api/v2/errors/unauthorized'
  end

  test 'legacy declarations expire sessions before authenticating supplied credentials' do
    set_basic_auth(users(:apiadmin), 'secret')
    @controller.expects(:authenticate).never

    get :index, session: { user: users(:apiadmin).id, expires_at: 5.minutes.ago.to_i }

    assert_response :unauthorized
    assert_nil session[:user]
    assert_nil session[:expires_at]
  end

  test 'legacy declarations still accept authenticated proxies' do
    @controller.expects(:auth_smart_proxy).returns(true)
    @controller.expects(:authenticate).never
    @controller.expects(:session_expiry).never

    get :index, session: { user: users(:apiadmin).id, expires_at: 5.minutes.ago.to_i }

    assert_response :success
  end
end
