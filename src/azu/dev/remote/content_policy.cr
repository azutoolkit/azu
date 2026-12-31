require "digest/sha256"
require "../../exception_page"
require "../dev_dashboard_component"

module Azu
  module Dev
    module Remote
      # What a browser may do with a page of the remote dashboard. The page shows what strangers sent to the app, on the machine of
      # somebody who may see production, so only the scripts written here run: each is named by its hash.
      module ContentPolicy
        alias Page = Components::DevDashboardComponent

        SCRIPTS = [Page::THEME_BOOT, Page::EDITOR, Page::DATABASE, Page::WORKFLOW, Page::CANVAS, Page::ERD, Page::MAP, Page::SCRIPT,
                   ExceptionPage::THEME_BOOT, ExceptionPage::SCRIPT].uniq!

        # `'self'` is for the diagrams' script. Styles are written into the page and by that script.
        HEADER = "default-src 'none'; script-src 'self' #{SCRIPTS.join(' ') { |script| "'sha256-#{Base64.strict_encode(Digest::SHA256.digest(script))}'" }}; " \
                 "style-src 'unsafe-inline'; img-src data:; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
      end
    end
  end
end
