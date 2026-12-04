module Lit
  class LocalizationKeysController < ::Lit::ApplicationController
    include Lit::TagFilterable

    before_action :find_localization_scope, except: %i[destroy find_localization]
    before_action :find_localization_key, only: %i[star destroy change_completed restore_deleted]

    helper_method :added_day_options, :added_day_value

    ADDED_DAY_OPTIONS_LIMIT = 10

    def index
      get_localization_keys
    end

    def not_translated
      @scope = @scope.not_completed
      @tag_options_scope = @tag_options_scope.not_completed
      @added_days_scope = @added_days_scope.not_completed
      get_localization_keys
    end

    def visited_again
      @scope = @scope.unscope(where: :is_deleted).not_active.visited_again
      @tag_options_scope =
        @tag_options_scope.unscope(where: :is_deleted).not_active.visited_again
      @added_days_scope = @added_days_scope.unscope(where: :is_deleted).not_active.visited_again
      get_localization_keys
    end

    def find_localization
      localization_key = Lit::LocalizationKey.find_by!(localization_key: params[:key])
      locale = Lit::Locale.find_by!(locale: params[:locale])
      localization = localization_key.localizations.find_by(locale_id: locale)
      render json: { path: localization_key_localization_path(localization_key, localization) }
    end

    def starred
      @scope = @scope.where(is_starred: true)
      @added_days_scope = @added_days_scope.where(is_starred: true)

      if defined?(Kaminari) && @scope.respond_to?(Kaminari.config.page_method_name)
        @scope = @scope.send(Kaminari.config.page_method_name, params[:page])
      end
      @scope = @scope.paginate(page: params[:page]) if defined?(WillPaginate) && @scope.respond_to?(:paginate)
      get_localization_keys
      render action: :index
    end

    def star
      @localization_key.toggle :is_starred
      @localization_key.save
      respond_to :js
    end

    def change_completed
      @localization_key.change_all_completed
      respond_to :js
    end

    def restore_deleted
      @localization_key.restore
      respond_to :js
    end

    def destroy
      @localization_key.soft_destroy
      respond_to :js
    end

    def batch_touch
      get_localization_keys
      localization_key_ids = @scope.distinct(false).pluck(:id)
      if localization_key_ids.any?
        @scope.distinct(false).update_all updated_at: Time.current
        Localization.where(localization_key_id: localization_key_ids).update_all updated_at: Time.current
      end
      respond_to :js
    end

    private

    def find_localization_key
      @localization_key = LocalizationKey.find params[:id].to_i
    end

    def find_localization_scope
      @search_options =
        if params.respond_to?(:permit)
          # `tags` is an array; a flat splat into #permit silently drops it.
          params.permit(:key, :key_prefix, :order, :tags, :show_empty_lookups, :added_from, :added_to, tags: [])
        else
          params.slice(*valid_keys)
        end
      @scope = LocalizationKey.distinct.active.preload(localizations: :locale).search(@search_options)
      # Options for the tag multiselect are computed from everything EXCEPT the
      # tag filter, otherwise picking one tag hides every tag it does not
      # co-occur with and OR-ing a second one becomes impossible.
      @tag_options_scope = LocalizationKey.distinct.active.search(@search_options.except(:tags))
      @added_days_scope = LocalizationKey.distinct.active.search(@search_options.except(:added_from, :added_to))
    end

    def get_localization_keys
      key_parts = @search_options[:key_prefix].to_s.split('.').length
      @prefixes =
        @scope.reorder(nil).distinct.pluck(:localization_key).map do |lk|
          lk.split('.').shift(key_parts + 1).join('.')
        end.uniq.sort
      if @search_options[:key_prefix].present?
        parts = @search_options[:key_prefix].split('.')
        @parent_prefix = parts[0, parts.length - 1].join('.')
      end
      if defined?(Kaminari) and @scope.respond_to?(Kaminari.config.page_method_name)
        @localization_keys = @scope.send(Kaminari.config.page_method_name, params[:page])
      elsif defined?(WillPaginate) and @scope.respond_to?(:paginate)
        @localization_keys = @scope.paginate(page: params[:page])
      else
        @localization_keys = @scope
      end
    end

    def valid_keys
      %w[key key_prefix order tags show_empty_lookups added_from added_to]
    end

    def added_day_value(name)
      LocalizationKeySearchQuery.parse_day(@search_options[name])&.iso8601
    end

    def added_day_options
      @_added_day_options ||=
        begin
          if LocalizationKey.connection.adapter_name.match?(/postg/i)
            zone = LocalizationKey.connection.quote(Time.zone.tzinfo.identifier)
            day = "DATE((#{LocalizationKey.quoted_table_name}.created_at AT TIME ZONE 'UTC') AT TIME ZONE #{zone})"
            LocalizationKey.where(id: @added_days_scope.reorder(nil).select(:id))
                           .where.not(created_at: nil)
                           .group(Arel.sql(day))
                           .order(Arel.sql("#{day} DESC"))
                           .limit(ADDED_DAY_OPTIONS_LIMIT)
                           .count
                           .map { |date, count| [date.to_s, count] }
          else
            []
          end
        end
    end

    def tag_options_key_scope
      @tag_options_scope
    end

    def grouped_localizations
      @_grouped_localizations ||=
        begin
          {}.tap do |hash|
            @localization_keys.each do |lk|
              hash[lk] = {}
              lk.localizations.each { |l| hash[lk][l.locale.locale.to_sym] = l }
            end
          end
        end
    end

    def localization_for(locale, localization_key)
      @_localization_for ||= {}
      key = [locale, localization_key]
      ret = @_localization_for[key]
      if ret == false
        nil
      elsif ret.nil?
        ret = grouped_localizations[localization_key][locale]
        unless ret
          Lit.init.cache.refresh_key("#{locale}.#{localization_key.localization_key}")
          ret = localization_key.localizations.where(locale_id: Lit.init.cache.find_locale(locale).id).first
        end
        @_localization_for[key] = ret ? ret : false

        ret ? ret : nil
      else
        ret
      end
    end
    helper_method :localization_for

    def versions?(localization)
      @_versions ||=
        begin
          ids = grouped_localizations.values.map(&:values).flatten.map(&:id)
          Lit::Localization
            .active
            .where(id: ids)
            .joins(:versions)
            .group("#{Lit::Localization.quoted_table_name}.id")
            .count
        end
      @_versions[localization.id].to_i > 0
    end
    helper_method :versions?
  end
end
