const DATASET = JSON.parse(Trusted.read("/data/dataset.json"))
const ITEMS_SQL = "SELECT id, name, category, price, quantity, active, tags, rating_score, rating_count FROM items WHERE price BETWEEN $1 AND $2 LIMIT $3"

class BenchmarkController < Controller
  # GET|POST /baseline11?a=13&b=42
  def baseline
    query = req["query"]
    total = query["a"].to_i + query["b"].to_i
    total += req["body"].to_i if req["method"] == "POST"
    render_text(total.to_s)
  end

  # GET /delay/:ms
  def delay
    ms = req["params"]["ms"].to_i
    sleep(ms / 1000.0) if ms > 0
    render_text(ms.to_s)
  end

  # GET /json/:count?m=3
  def json_items
    m = (req["query"]["m"] || "1").to_i
    items = DATASET.take(req["params"]["count"].to_i).map do |item|
      item.merge({"total": item["price"] * item["quantity"] * m})
    end
    render_json({"items": items, "count": items.length})
  end

  # POST /json?k=2
  def json_reorder
    document = JSON.parse(req["body"]) rescue nil
    return render_json({"error": "invalid JSON"}, 400) if document.nil?

    render_json(@_reorder(document, req["query"]["k"].to_i))
  end

  # POST /echo
  def echo_body
    {
      "status": 200,
      "headers": {"Content-Type": "application/octet-stream"},
      "body": raw_body()
    }
  end

  # GET /async-db?min=10&max=50&limit=20
  def async_db
    query = req["query"]
    min = (query["min"] || "10").to_i
    max = (query["max"] || "50").to_i
    limit = (query["limit"] || "50").to_i.clamp(1, 50)
    items = Item.find_by_sql(ITEMS_SQL, [
      min,
      max,
      limit
    ]).map { |row| @_item(row) }
    render_json({"items": items, "count": items.length})
  end

  # GET /fortunes
  def fortunes
    rows = Item.find_by_sql("SELECT id, message FROM fortune", [])
    rows = rows + [{"id": 0, "message": "Additional fortune added at request time."}]
    @page = FortunesPage.new(rows.sort_by { |row| row["message"] })
    render("fortunes/index", {}, {"layout": false})
  end

  private

  def _item(row)
    {
      "id": row["id"],
      "name": row["name"],
      "category": row["category"],
      "price": row["price"],
      "quantity": row["quantity"],
      "active": row["active"],
      "tags": row["tags"],
      "rating": {"score": row["rating_score"], "count": row["rating_count"]}
    }
  end

  def _reorder(node, k)
    if type(node) == "array"
      if node.length < 2
        return node.map { |child| @_reorder(child, k) }
      end

      reversed = node.reverse.map { |child| @_reorder(child, k) }
      shift = k % node.length
      return reversed if shift == 0

      return reversed.drop(node.length - shift) + reversed.take(node.length - shift)
    end
    if type(node) == "hash"
      return node.transform_values { |child| @_reorder(child, k) }
    end

    node
  end
end
