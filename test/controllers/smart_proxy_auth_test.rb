require 'test_helper'

class SmartProxyAuthApiUserTest < ActionController::TestCase
  tests 'api/v2/config_reports'

  setup do
    User.current = nil
    reset_api_credentials
    Setting[:restrict_registered_smart_proxies] = true
    @controller.stubs(:auth_smart_proxy).returns(false)
  end

  test 'valid Basic credentials authenticate the user' do
    set_basic_auth(users(:apiadmin), 'secret')

    post :create, params: { config_report: read_json_fixture('reports/empty.json') }

    assert_response :created
    assert_equal users(:apiadmin).id, session[:user]
    assert session[:api_authenticated_session]
  end

  test 'invalid Basic credentials return an authentication error' do
    set_basic_auth(users(:apiadmin), 'incorrect-password')
    @controller.expects(:authorized).never
    @controller.expects(:update_activity_time).never

    post :create

    assert_response :unauthorized
    assert_template 'api/v2/errors/unauthorized'
    assert_nil session[:user]
  end

  test 'missing credentials return an authentication error' do
    @controller.expects(:set_taxonomy).never
    @controller.expects(:update_activity_time).never

    post :create

    assert_response :unauthorized
    assert_template 'api/v2/errors/unauthorized'
  end

  [false, true].each do |send_credentials|
    test "expired sessions are cleared before authentication with credentials supplied: #{send_credentials}" do
      set_basic_auth(users(:apiadmin), 'secret') if send_credentials
      @controller.expects(:authenticate).never
      @controller.expects(:authorized).never
      @controller.expects(:set_taxonomy).never
      @controller.expects(:update_activity_time).never

      post :create, session: { user: users(:apiadmin).id, expires_at: 5.minutes.ago.to_i }

      assert_response :unauthorized
      assert_nil session[:user]
      assert_nil session[:expires_at]
    end
  end

  test 'an unexpired session authenticates the user and refreshes activity' do
    travel_to Time.current.change(usec: 0) do
      post :create, params: { config_report: read_json_fixture('reports/empty.json') },
        session: { user: users(:apiadmin).id, expires_at: 30.seconds.from_now.to_i, api_authenticated_session: true }

      assert_response :created
      assert_equal users(:apiadmin).id, session[:user]
      assert_equal Setting[:idle_timeout].minutes.from_now.to_i, session[:expires_at]
    end
  end

  test 'permission denial preserves the session expiry without refreshing activity' do
    expires_at = 30.seconds.from_now.to_i
    @controller.stubs(:authorized).returns(false)
    @controller.expects(:update_activity_time).never

    post :create, session: { user: users(:apiadmin).id, expires_at: expires_at }

    assert_response :forbidden
    assert_template 'api/v2/errors/access_denied'
    assert_equal expires_at, session[:expires_at]
  end

  test 'disabled session users are rejected before checking permissions' do
    users(:apiadmin).update_column(:disabled, true)
    @controller.expects(:authorized).never
    @controller.expects(:update_activity_time).never

    post :create, session: { user: users(:apiadmin).id, expires_at: 30.seconds.from_now.to_i }

    assert_response :unauthorized
  end

  test 'an accepted proxy bypasses user authentication and session expiry' do
    expires_at = 5.minutes.ago.to_i
    @controller.expects(:auth_smart_proxy).returns(true)
    @controller.expects(:authenticate).never
    @controller.expects(:session_expiry).never
    @controller.expects(:update_activity_time).never

    post :create, params: { config_report: read_json_fixture('reports/empty.json') },
      session: { user: users(:apiadmin).id, expires_at: expires_at }

    assert_response :created
    assert_equal expires_at, session[:expires_at]
  end
end

class SmartProxyAuthApiTest < ActionController::TestCase
  tests 'api/v2/config_reports'

  def test_require_smart_proxy_or_login_accepts_callable_features
    assert_raise ArgumentError, 'test' do
      @controller.send(:require_smart_proxy_or_login, proc { raise ArgumentError, 'test' })
    end
  end

  def test_certificate_with_dn_permits_access
    Setting[:ssl_client_dn_env] = 'SSL_CLIENT_S_DN'
    Setting[:ssl_client_verify_env] = 'SSL_CLIENT_VERIFY'
    @request.env['HTTPS'] = 'on'
    @request.env['SSL_CLIENT_S_DN'] = 'CN=proxy.example.com,DN=example,DN=com'
    @request.env['SSL_CLIENT_VERIFY'] = 'SUCCESS'
    CertificateExtract.expects(:new).never

    proxy = FactoryBot.create(:smart_proxy, :url => 'https://proxy.example.com:8443')
    assert @controller.send(:auth_smart_proxy)
    assert_equal proxy, @controller.detected_proxy
  end

  def test_multiple_proxies_with_same_hostname
    Setting[:ssl_client_dn_env] = 'SSL_CLIENT_S_DN'
    Setting[:ssl_client_verify_env] = 'SSL_CLIENT_VERIFY'
    @request.env['HTTPS'] = 'on'
    @request.env['SSL_CLIENT_S_DN'] = 'CN=proxy.example.com'
    @request.env['SSL_CLIENT_VERIFY'] = 'SUCCESS'

    proxy1 = FactoryBot.create(:smart_proxy, :url => 'https://proxy.example.com:8443')
    proxy2 = FactoryBot.create(:smart_proxy, :url => 'https://proxy.example.com/pulp/api/v3/smart_proxy')
    assert @controller.send(:auth_smart_proxy)
    assert_includes [proxy1, proxy2], @controller.detected_proxy
  end

  def test_wild_card_certificates_are_supported
    Setting[:ssl_client_dn_env] = 'SSL_CLIENT_S_DN'
    Setting[:ssl_client_verify_env] = 'SSL_CLIENT_VERIFY'
    @request.env['HTTPS'] = 'on'
    @request.env['SSL_CLIENT_S_DN'] = '/C=CZ/ST=Czech Republic/L=Brno/O=Ares/CN=*.example.com,DN=example,DN=com'
    @request.env['SSL_CLIENT_VERIFY'] = 'SUCCESS'

    proxy = FactoryBot.create(:smart_proxy, :url => 'https://proxy.example.com:8443')
    assert @controller.send(:auth_smart_proxy)
    assert_equal proxy, @controller.detected_proxy
  end

  def test_wild_card_certificates_matches_correctly
    Setting[:ssl_client_dn_env] = 'SSL_CLIENT_S_DN'
    Setting[:ssl_client_verify_env] = 'SSL_CLIENT_VERIFY'
    @request.env['HTTPS'] = 'on'
    @request.env['SSL_CLIENT_S_DN'] = '/C=CZ/ST=Czech Republic/L=Brno/O=Ares/CN=*.example.org,DN=example,DN=com'
    @request.env['SSL_CLIENT_VERIFY'] = 'SUCCESS'

    FactoryBot.create(:smart_proxy, :url => 'https://proxy.example.com:8443')
    refute @controller.send(:auth_smart_proxy)
  end

  def test_wild_card_certificates_supports_only_one_wild_card
    Setting[:ssl_client_dn_env] = 'SSL_CLIENT_S_DN'
    Setting[:ssl_client_verify_env] = 'SSL_CLIENT_VERIFY'
    @request.env['HTTPS'] = 'on'
    @request.env['SSL_CLIENT_S_DN'] = 'CN=*.*.com'
    @request.env['SSL_CLIENT_VERIFY'] = 'SUCCESS'

    FactoryBot.create(:smart_proxy, :url => 'https://proxy.example.com:8443')
    refute @controller.send(:auth_smart_proxy)
  end

  def test_wild_card_certificates_supports_escapes_dots_correctly
    Setting[:ssl_client_dn_env] = 'SSL_CLIENT_S_DN'
    Setting[:ssl_client_verify_env] = 'SSL_CLIENT_VERIFY'
    @request.env['HTTPS'] = 'on'
    @request.env['SSL_CLIENT_S_DN'] = 'CN=*.example.com'
    @request.env['SSL_CLIENT_VERIFY'] = 'SUCCESS'

    FactoryBot.create(:smart_proxy, :url => 'https://proxyXexampleXcom:8443')
    refute @controller.send(:auth_smart_proxy)
  end

  def test_certificate_with_dn_and_empty_san_permits_access
    Setting[:ssl_client_dn_env] = 'SSL_CLIENT_S_DN'
    Setting[:ssl_client_verify_env] = 'SSL_CLIENT_VERIFY'
    @request.env['HTTPS'] = 'on'
    @request.env['SSL_CLIENT_CERT'] = 'raw certificate'
    @request.env['SSL_CLIENT_VERIFY'] = 'SUCCESS'

    mock_cert = mock()
    mock_cert.expects(:subject).at_least_once.returns('proxy.example.com')
    mock_cert.expects(:subject_alternative_names).at_least_once.returns([])
    CertificateExtract.expects(:new).with('raw certificate').returns(mock_cert)

    proxy = FactoryBot.create(:smart_proxy, :url => 'https://proxy.example.com:8443')
    assert @controller.send(:auth_smart_proxy)
    assert_equal proxy, @controller.detected_proxy
  end

  def test_certificate_with_sans_permits_access
    Setting[:ssl_client_cert_env] = 'SSL_CLIENT_CERT'
    Setting[:ssl_client_verify_env] = 'SSL_CLIENT_VERIFY'
    @request.env['SSL_CLIENT_CERT'] = 'raw certificate'
    @request.env['SSL_CLIENT_VERIFY'] = 'SUCCESS'
    @request.env['HTTPS'] = 'on'

    mock_cert = mock()
    mock_cert.expects(:subject).at_least_once.returns('subject.example.com')
    mock_cert.expects(:subject_alternative_names).at_least_once.returns(['san1.example.com', 'san2.example.com'])
    CertificateExtract.expects(:new).with('raw certificate').returns(mock_cert)

    proxy = FactoryBot.create(:smart_proxy, :url => 'https://san2.example.com:8443')
    assert @controller.send(:auth_smart_proxy)
    assert_equal proxy, @controller.detected_proxy
  end

  def test_trusted_puppet_master_hosts_by_ipv4_match
    Resolv.any_instance.expects(:getnames).with('127.0.0.2').returns([])
    @request.env['REMOTE_ADDR'] = '127.0.0.2'
    Setting[:trusted_hosts] = ['127.0.0.2']
    assert @controller.send(:auth_smart_proxy)
  end

  def test_trusted_puppet_master_hosts_by_ipv4_no_match
    @request.env['REMOTE_ADDR'] = '127.0.0.2'
    refute @controller.send(:auth_smart_proxy)
  end

  def test_trusted_puppet_master_hosts_by_ipv4_subnet_match
    Resolv.any_instance.expects(:getnames).with('10.0.0.1').returns([])
    @request.env['REMOTE_ADDR'] = '10.0.0.1'
    Setting[:trusted_hosts] = ['10.0.0.1/8']
    assert @controller.send(:auth_smart_proxy)
  end

  def test_trusted_puppet_master_hosts_by_ipv4_subnet_no_match
    Resolv.any_instance.expects(:getnames).with('10.0.0.1').returns([])
    @request.env['REMOTE_ADDR'] = '10.0.0.1'
    Setting[:trusted_hosts] = ['11.0.0.1/8']
    refute @controller.send(:auth_smart_proxy)
  end

  def test_trusted_puppet_master_hosts_by_ipv6_match
    @request.env['REMOTE_ADDR'] = '::ffff:127.0.0.1'
    Setting[:trusted_hosts] = ['::ffff:127.0.0.1']
    assert @controller.send(:auth_smart_proxy)
  end

  def test_trusted_puppet_master_hosts_by_ipv6_no_match
    @request.env['REMOTE_ADDR'] = '::ffff:127.0.0.1'
    refute @controller.send(:auth_smart_proxy)
  end

  def test_trusted_puppet_master_hosts_by_ipv6_subnet_match
    Resolv.any_instance.expects(:getnames).with('2001:db8:beef::1').returns([])
    @request.env['REMOTE_ADDR'] = '2001:db8:beef::1'
    Setting[:trusted_hosts] = ['2001:db8:beef::/48']
    assert @controller.send(:auth_smart_proxy)
  end

  def test_trusted_puppet_master_hosts_by_ipv6_subnet_no_match
    Resolv.any_instance.expects(:getnames).with('2001:db8:beef::1').returns([])
    @request.env['REMOTE_ADDR'] = '2001:db8:beef::1'
    Setting[:trusted_hosts] = ['2001:db8:cafe::/48']
    refute @controller.send(:auth_smart_proxy)
  end

  def test_non_ssl_loopback_does_not_match_proxy_urls
    # Ensure non-SSL loopback requests don't match against registered proxy URLs
    Resolv.any_instance.expects(:getnames).with('127.0.0.1').returns(['localhost'])
    @request.env['REMOTE_ADDR'] = '127.0.0.1'
    @request.stubs(:ssl?).returns(false)

    # Proxy registered with localhost URL
    proxy = FactoryBot.create(:smart_proxy, :url => 'http://localhost:8443')
    SmartProxy.expects(:unscoped).returns(stub(all: [proxy]))

    # trusted_hosts is empty - should NOT match
    Setting[:trusted_hosts] = []

    refute @controller.send(:auth_smart_proxy)
  end
end

class SmartProxyAuthHostsController < HostsController
  add_smart_proxy_filters :index

  def index
    render plain: 'authenticated'
  end
end

class SmartProxyAuthWebUITest < ActionController::TestCase
  tests SmartProxyAuthHostsController

  setup do
    @routes = ActionDispatch::Routing::RouteSet.new
    @routes.draw { get 'smart_proxy_auth_hosts', to: 'smart_proxy_auth_hosts#index' }
  end

  [:json, :yaml].each do |format|
    test "a web controller authenticates a valid session for #{format}" do
      User.current = nil
      reset_api_credentials
      Setting[:restrict_registered_smart_proxies] = true
      @controller.stubs(:auth_smart_proxy).returns(false)

      get :index, format: format, session: set_session_user

      assert_response :success
      assert_equal users(:admin).id, session[:user]
      assert_equal 'authenticated', response.body
    end

    test "a web controller rejects a disabled current user for #{format}" do
      users(:admin).update_column(:disabled, true)
      User.current = users(:admin)
      reset_api_credentials
      Setting[:restrict_registered_smart_proxies] = true
      @controller.stubs(:auth_smart_proxy).returns(false)
      @controller.expects(:authorized).never

      get :index, format: format, session: set_session_user

      assert_redirected_to Rails.application.routes.url_helpers.login_users_path
      assert_nil session[:user]
    end
  end

  def test_web_user_fallback_runs_login_and_account_checks
    User.current = users(:admin)

    @controller.stubs(:auth_smart_proxy).returns(false)
    @controller.expects(:require_login).returns(true)
    @controller.expects(:check_user_enabled).returns(true)
    @controller.stubs(:authorize).returns(true)
    @controller.stubs(:verify_authenticity_token).returns(true)
    @controller.stubs(:set_taxonomy).returns(true)
    @controller.stubs(:session_expiry).returns(true)
    @controller.stubs(:update_activity_time).returns(true)

    assert @controller.send(:require_smart_proxy_or_login)
  end

  def test_web_user_fallback_denies_failed_login
    User.current = nil

    @controller.stubs(:auth_smart_proxy).returns(false)
    @controller.stubs(:require_login).returns(false)

    @controller.stubs(:performed?).returns(false)
    @controller.expects(:render_error).with('access_denied', status: :forbidden)

    refute @controller.send(:require_smart_proxy_or_login)
  end
end
