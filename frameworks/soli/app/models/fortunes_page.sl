# What the view of /fortunes shows. Soli never keeps the HTML of a view given an
# object, so each request renders the page.
class FortunesPage
  rows: Any

  new(rows)
    @rows = rows
  end
end
