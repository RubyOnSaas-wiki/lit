require 'test_helper'

module Lit
  # Filtering the localization key lists by the day a key was added.
  class LocalizationKeysAddedDatesControllerTest < ActionController::TestCase
    tests Lit::LocalizationKeysController
    fixtures :all

    setup do
      Lit.authentication_function = nil
      I18n.locale = :en
      @routes = Lit::Engine.routes

      Lit::LocalizationKey.update_all(created_at: Time.utc(2023, 6, 1, 12))
      @old = added(:hello_world, Time.utc(2024, 11, 30, 12))
      @mid = added(:string, Time.utc(2024, 12, 2, 12))
      @new = added(:array, Time.utc(2024, 12, 3, 9))
    end

    test 'from only keeps keys added on that day or later' do
      get :index, params: { added_from: '2024-12-02' }

      assert_response :success
      assert_equal [@mid, @new].sort_by(&:id), listed.sort_by(&:id)
    end

    test 'to only keeps keys added on that day or earlier' do
      get :index, params: { added_to: '2024-12-02' }

      assert_includes listed, @old
      assert_includes listed, @mid
      assert_not_includes listed, @new
    end

    test 'from and to together keep the days in between' do
      get :index, params: { added_from: '2024-11-30', added_to: '2024-12-02' }

      assert_equal [@old, @mid].sort_by(&:id), listed.sort_by(&:id)
    end

    test 'the to day is included up to its last second' do
      @mid.update_column(:created_at, Time.utc(2024, 12, 2, 23, 59, 59, 999_999))
      @new.update_column(:created_at, Time.utc(2024, 12, 3, 0, 0, 0))

      get :index, params: { added_from: '2024-12-02', added_to: '2024-12-02' }

      assert_equal [@mid], listed
    end

    test 'days are counted in Time.zone' do
      @mid.update_column(:created_at, Time.utc(2024, 12, 2, 23, 30))

      Time.use_zone('Copenhagen') do
        get :index, params: { added_from: '2024-12-03', added_to: '2024-12-03' }

        assert_equal [@mid, @new].sort_by(&:id), listed.sort_by(&:id)
        assert_equal ['2024-12-03', 2], day_options.first
        assert_select "tr.localization_key_row[data-id='#{@mid.id}'] .added_at", /2024-12-03/
      end
    end

    test 'the same key falls on the previous day in UTC' do
      @mid.update_column(:created_at, Time.utc(2024, 12, 2, 23, 30))

      Time.use_zone('UTC') do
        get :index, params: { added_from: '2024-12-03', added_to: '2024-12-03' }

        assert_equal [@new], listed
      end
    end

    ['garbage', '2024-02-30', '0000-01-01', '12024-01-01', '2024-12-2', ''].each do |value|
      test "an invalid date #{value.inspect} is ignored" do
        get :index, params: { added_from: value, added_to: value }

        assert_response :success
        assert_includes listed, @old
        assert_includes listed, @new
      end
    end

    test 'a date sent as an array is ignored' do
      get :index, params: { added_from: ['2024-12-03'] }

      assert_response :success
      assert_includes listed, @old
    end

    test 'works together with the tag filter' do
      billing = Lit::Tag.create!(name: 'billing')
      @old.tags << billing
      @mid.tags << billing

      get :index, params: { tags: ['billing'], added_from: '2024-12-01' }

      assert_equal [@mid], listed
    end

    test 'works together with the key search' do
      get :index, params: { key: 'scopes.string', added_to: '2024-12-01' }
      assert_empty listed

      get :index, params: { key: 'scopes.string', added_from: '2024-12-02' }
      assert_equal [@mid], listed
    end

    test 'works together with the key prefix' do
      get :index, params: { key_prefix: 'scopes', added_from: '2024-12-03' }

      assert_equal [@new], listed
    end

    test 'the sidebar links and the batch touch link keep the dates' do
      get :index, params: { added_from: '2024-12-02', added_to: '2024-12-03' }

      Lit::LocalizationKey.order_options.each do |order|
        assert_select 'a[href*=?][href*=?][href*=?]',
                      "order=#{order.sub(' ', '+')}", 'added_from=2024-12-02', 'added_to=2024-12-03'
      end
      assert_select 'li.key_prefix a[href*=?]', 'added_from=2024-12-02'
      assert_match(/batch_touch[^"']*added_from=2024-12-02/, response.body)
    end

    test 'the form shows the dates and a link clears them' do
      get :index, params: { key: 'scopes', added_from: '2024-12-02', added_to: '2024-12-03' }

      assert_select 'input[type=date][name=added_from][value=?]', '2024-12-02'
      assert_select 'input[type=date][name=added_to][value=?]', '2024-12-03'
      assert_select 'a.added_filter_clear[href*=?]', 'key=scopes' do |links|
        assert_no_match(/added_/, links.first['href'])
      end
    end

    test 'each date field has its own visible label' do
      get :index

      assert_select '.added_filter label[for=added_from]', 'from'
      assert_select '.added_filter label[for=added_to]', 'to'
    end

    test 'no clear link while no date is set' do
      get :index

      assert_select 'a.added_filter_clear', false
      assert_select 'input[type=date][name=added_from]:not([value])'
    end

    test 'quick links list the latest days with how many keys were added' do
      get :index

      assert_equal [['2024-12-03', 1], ['2024-12-02', 1], ['2024-11-30', 1], ['2023-06-01', 3]],
                   day_options
      assert_select '.added_days a[href*=?][href*=?]', 'added_from=2024-12-02', 'added_to=2024-12-02',
                    text: /2024-12-02\s+\(1\)/
    end

    test 'quick links ignore the date filter itself and mark the chosen day' do
      get :index, params: { added_from: '2024-12-02', added_to: '2024-12-02' }

      assert_equal 4, day_options.size
      assert_select '.added_days li.active a', /2024-12-02/
      assert_select '.added_days li.active', 1
    end

    test 'quick links follow the other filters' do
      get :index, params: { key: 'scopes.string' }

      assert_equal [['2024-12-02', 1]], day_options
    end

    test 'quick links stop at the ten latest days' do
      12.times do |i|
        Lit::LocalizationKey.create!(localization_key: "days.k#{i}", created_at: Time.utc(2099, 1, 1 + i, 12))
      end

      get :index

      days = day_options.map(&:first)
      assert_equal (3..12).map { |d| format('2099-01-%02d', d) }.reverse, days
    end

    test 'quick links skip keys without a created_at' do
      @old.update_column(:created_at, nil)

      get :index

      assert_not_includes day_options.map(&:first), ''
      assert_response :success
    end

    test 'filters the not_translated tab and its quick links' do
      @mid.update_column(:is_completed, true)

      get :not_translated, params: { added_from: '2024-12-02' }

      assert_response :success
      assert_equal [@new], listed
      assert_not_includes day_options.map(&:first), '2024-12-02'
      assert_select 'a[href*=?]', '/not_translated?added_from=2024-12-02', minimum: 1
    end

    test 'filters the starred tab and its quick links' do
      @mid.update_column(:is_starred, true)
      @old.update_column(:is_starred, true)

      get :starred, params: { added_from: '2024-12-01' }

      assert_equal [@mid], listed
      assert_equal [['2024-12-02', 1], ['2024-11-30', 1]], day_options
    end

    test 'filters the visited again tab' do
      [@old, @mid].each { |key| key.update_columns(is_deleted: true, is_visited_again: true) }

      get :visited_again, params: { added_from: '2024-12-01' }

      assert_equal [@mid], listed
      assert_equal [['2024-12-02', 1], ['2024-11-30', 1]], day_options
    end

    test 'a restored key keeps the day it was first added' do
      @mid.soft_destroy
      Lit.init.cache.send(:find_or_create_localization_key, @mid.localization_key)
      assert @mid.reload.is_visited_again
      @mid.restore

      get :not_translated, params: { added_from: '2024-12-03' }
      assert_not_includes listed, @mid

      get :not_translated, params: { added_from: '2024-12-02', added_to: '2024-12-02' }
      assert_equal [@mid], listed
    end

    test 'each row shows the day its key was added' do
      get :index

      assert_select "tr.localization_key_row[data-id='#{@mid.id}'] .added_at", /2024-12-02/
    end

    test 'batch touch honours the date filter' do
      Lit::LocalizationKey.update_all(updated_at: 2.days.ago)
      before = @old.reload.updated_at

      post :batch_touch, params: { added_from: '2024-12-02' }, xhr: true

      assert_operator @mid.reload.updated_at, :>, 1.hour.ago
      assert_operator @new.reload.updated_at, :>, 1.hour.ago
      assert_equal before.to_i, @old.reload.updated_at.to_i
    end

    private

    def added(fixture, time)
      lit_localization_keys(fixture).tap { |key| key.update_column(:created_at, time) }
    end

    # Rendering the page looks up Lit's own texts, which adds `lit.*` keys today.
    def listed
      assigns(:localization_keys).to_a.reject { |key| key.localization_key.start_with?('lit.') }
    end

    def day_options
      today = Time.zone.today.iso8601
      @controller.send(:added_day_options).reject { |day, _| day == today }
    end
  end
end
