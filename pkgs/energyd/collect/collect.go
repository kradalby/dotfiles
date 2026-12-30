// Package collect moves data from each source into the ledger store.
package collect

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"slices"
	"strconv"
	"time"

	"energyd/db"
	"energyd/db/dbsqlc"
	"energyd/nextenergy"
	"energyd/tz"
)

const (
	maxReplyBytes = 16 << 20
	periodSecs    = 15 * 60

	elecKey = "electricity"
	gasKey  = "gas"

	// recentDays is how far back corrections are re-read each poll.
	recentDays = 7
	// catchUpDays is how far back a poll looks for days an outage left out. A longer
	// outage needs a backfill.
	catchUpDays = 60

	energyZeroURL = "https://public.api.energyzero.nl/public/v1/prices"
	metNoURL      = "https://api.met.no/weatherapi/locationforecast/2.0/compact"
	// metNoUserAgent is the contact MET Norway requires. It refuses requests without.
	metNoUserAgent  = "energyd github.com/kradalby/dotfiles"
	openMeteoOldURL = "https://archive-api.open-meteo.com/v1/archive"

	// minWeatherHours keeps a mean of a few hours from standing in for a whole day.
	// It leaves room for a 23-hour day and a short outage.
	minWeatherHours = 20
)

// ErrEmpty means a source answered successfully with no usable data. An empty
// 200 is how these sources fail, so it must never read as success.
var ErrEmpty = errors.New("collect: empty reply")

var errNotFound = errors.New("collect: not found")

func getJSON(ctx context.Context, client *http.Client, rawURL string, out any) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
	if err != nil {
		return fmt.Errorf("build request: %w", err)
	}

	resp, err := client.Do(req)
	if err != nil {
		return fmt.Errorf("request: %w", err)
	}
	defer func() { _ = resp.Body.Close() }()

	if resp.StatusCode == http.StatusNotFound {
		return errNotFound
	}

	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("HTTP %d from %s", resp.StatusCode, req.URL.Host)
	}

	if err := json.NewDecoder(io.LimitReader(resp.Body, maxReplyBytes)).Decode(out); err != nil {
		return fmt.Errorf("decode reply from %s: %w", req.URL.Host, err)
	}

	return nil
}

// Meter polls the HomeWizard P1 meter's local v1 API.
type Meter struct {
	DB     *db.DB
	HTTP   *http.Client
	Target string
}

// Poll stores the registers. Only the first reading of each 15-minute period is
// kept, so polling faster costs nothing.
func (m *Meter) Poll(ctx context.Context, now time.Time) error {
	var data struct {
		Import float64 `json:"total_power_import_kwh"`
		Export float64 `json:"total_power_export_kwh"`
		Gas    float64 `json:"total_gas_m3"`
	}

	if err := getJSON(ctx, m.HTTP, "http://"+m.Target+"/api/v1/data", &data); err != nil {
		return fmt.Errorf("meter: %w", err)
	}

	// shortcut: treats a zero gas register as broken, which assumes a gas meter.
	// Make it depend on the contract if this home ever goes all-electric.
	if data.Import == 0 || data.Gas == 0 {
		return fmt.Errorf("meter: %w", ErrEmpty)
	}

	err := m.DB.InsertReading(ctx, dbsqlc.InsertReadingParams{
		PeriodStart: now.Unix() - now.Unix()%periodSecs,
		ReadAt:      now.Unix(),
		ImportKwh:   data.Import,
		ExportKwh:   data.Export,
		GasM3:       data.Gas,
	})
	if err != nil {
		return fmt.Errorf("meter: store: %w", err)
	}

	return nil
}

// Prices fetches day-ahead prices from EnergyZero's public API.
type Prices struct {
	DB      *db.DB
	HTTP    *http.Client
	BaseURL string
}

// NewPrices builds a fetcher for the real feed.
func NewPrices(d *db.DB, client *http.Client) *Prices {
	return &Prices{DB: d, HTTP: client, BaseURL: energyZeroURL}
}

type priceRow struct {
	Start time.Time `json:"start"`
	End   time.Time `json:"end"`
	Price struct {
		Value string `json:"value"`
	} `json:"price"`
}

func (p *Prices) fetch(ctx context.Context, day time.Time, interval, energyType string) ([]priceRow, error) {
	q := url.Values{
		"date":       {day.In(tz.Amsterdam).Format("02-01-2006")},
		"interval":   {interval},
		"energyType": {energyType},
	}

	var data struct {
		Base []priceRow `json:"base"`
	}

	// EnergyZero answers 404 when it has no rows for this date and resolution.
	err := getJSON(ctx, p.HTTP, p.BaseURL+"?"+q.Encode(), &data)
	if errors.Is(err, errNotFound) {
		return nil, nil
	}

	if err != nil {
		return nil, fmt.Errorf("prices: %w", err)
	}

	return data.Base, nil
}

// Recent reads today, then every nearby day the store does not hold whole, so an
// outage heals itself. Today is always read, because only a read proves the feed
// works. Tomorrow is simply absent until published, so another day having no
// prices is not an error.
func (p *Prices) Recent(ctx context.Context, now time.Time) error {
	today := tz.Day(now)

	todayErr := p.Fetch(ctx, today)
	if todayErr != nil && !errors.Is(todayErr, ErrEmpty) {
		return todayErr
	}

	for d := today.AddDate(0, 0, 1); !d.Before(today.AddDate(0, 0, -recentDays)); d = d.AddDate(0, 0, -1) {
		if d.Equal(today) {
			continue
		}

		if err := p.FetchMissing(ctx, d); err != nil && !errors.Is(err, ErrEmpty) {
			return err
		}
	}

	return todayErr
}

// FetchMissing fetches one local day unless all its prices are stored.
func (p *Prices) FetchMissing(ctx context.Context, day time.Time) error {
	stored, err := p.stored(ctx, day)
	if err != nil || stored {
		return err
	}

	return p.Fetch(ctx, day)
}

func (p *Prices) stored(ctx context.Context, day time.Time) (bool, error) {
	from, to := day.Unix(), day.AddDate(0, 0, 1).Unix()

	elec, err := p.DB.PricesBetween(ctx, dbsqlc.PricesBetweenParams{Energy: elecKey, FromTs: from, ToTs: to})
	if err != nil {
		return false, fmt.Errorf("prices: stored: %w", err)
	}

	covered := from
	for _, r := range elec {
		if r.PeriodStart > covered {
			return false, nil
		}

		covered = max(covered, r.PeriodEnd)
	}

	// A gas day starts at 06:00, so noon is inside the one that carries this date.
	noon := day.Add(12 * time.Hour).Unix()

	gas, err := p.DB.PricesBetween(ctx, dbsqlc.PricesBetweenParams{Energy: gasKey, FromTs: noon, ToTs: noon + 1})
	if err != nil {
		return false, fmt.Errorf("prices: stored: %w", err)
	}

	return covered >= to && len(gas) > 0, nil
}

func hasDay(rows []priceRow, day time.Time) bool {
	return slices.ContainsFunc(rows, func(r priceRow) bool { return tz.Day(r.Start).Equal(day) })
}

// Fetch stores one local day's prices, and any other day the answer holds: how
// much one answer spans has changed before. Days from before the quarter-hour
// market have no quarter rows, and hours stand in. The new gas day publishes well
// after local midnight, so missing gas alone is not an error, but every cost
// depends on electricity, so an answer without this day's electricity is.
func (p *Prices) Fetch(ctx context.Context, day time.Time) error {
	day = tz.Day(day)

	elec, err := p.fetch(ctx, day, "INTERVAL_QUARTER", "ENERGY_TYPE_ELECTRICITY")
	if err != nil {
		return err
	}

	if !hasDay(elec, day) {
		if elec, err = p.fetch(ctx, day, "INTERVAL_HOUR", "ENERGY_TYPE_ELECTRICITY"); err != nil {
			return err
		}
	}

	gas, err := p.fetch(ctx, day, "INTERVAL_DAY", "ENERGY_TYPE_GAS")
	if err != nil {
		return err
	}

	err = p.DB.Tx(ctx, func(q *dbsqlc.Queries) error {
		if err := storePrices(ctx, q, elecKey, elec); err != nil {
			return err
		}

		return storePrices(ctx, q, gasKey, gas)
	})
	if err != nil {
		return err
	}

	if !hasDay(elec, day) {
		return fmt.Errorf("prices %s: no electricity: %w", tz.DateString(day), ErrEmpty)
	}

	return nil
}

func storePrices(ctx context.Context, q *dbsqlc.Queries, energy string, rows []priceRow) error {
	for _, r := range rows {
		value, err := strconv.ParseFloat(r.Price.Value, 64)
		if err != nil {
			return fmt.Errorf("prices: bad %s value at %s", energy, r.Start.Format(time.RFC3339))
		}

		err = q.UpsertPrice(ctx, dbsqlc.UpsertPriceParams{
			Energy:      energy,
			PeriodStart: r.Start.Unix(),
			PeriodEnd:   r.End.Unix(),
			EurExVat:    value,
		})
		if err != nil {
			return fmt.Errorf("prices: store: %w", err)
		}
	}

	return nil
}

// Weather fetches daily mean temperature from Open-Meteo.
type Weather struct {
	DB          *db.DB
	HTTP        *http.Client
	ForecastURL string
	ArchiveURL  string
	Latitude    float64
	Longitude   float64

	lastModified string
}

// NewWeather builds a fetcher for the real service.
func NewWeather(d *db.DB, client *http.Client, latitude, longitude float64) *Weather {
	return &Weather{
		DB: d, HTTP: client, ForecastURL: metNoURL, ArchiveURL: openMeteoOldURL,
		Latitude: latitude, Longitude: longitude,
	}
}

func (w *Weather) query() url.Values {
	return url.Values{
		"latitude":  {strconv.FormatFloat(w.Latitude, 'f', 2, 64)},
		"longitude": {strconv.FormatFloat(w.Longitude, 'f', 2, 64)},
		"daily":     {"temperature_2m_mean"},
		"timezone":  {tz.Amsterdam.String()},
	}
}

type weatherHour struct {
	at   time.Time
	temp float64
}

// Poll stores yr.no's hours and rebuilds the recent days from them. yr.no only
// looks forward, so a past hour keeps the last forecast made for it.
func (w *Weather) Poll(ctx context.Context, now time.Time) error {
	hours, err := w.forecast(ctx)
	if err != nil {
		return fmt.Errorf("weather: %w", err)
	}

	today := tz.Day(now)

	return w.DB.Tx(ctx, func(q *dbsqlc.Queries) error {
		for _, h := range hours {
			err := q.UpsertWeatherHour(ctx, dbsqlc.UpsertWeatherHourParams{HourTs: h.at.Unix(), TempC: h.temp})
			if err != nil {
				return fmt.Errorf("weather: store hour: %w", err)
			}
		}

		for d := today.AddDate(0, 0, -recentDays); !d.After(today); d = d.AddDate(0, 0, 1) {
			if err := storeDayFromHours(ctx, q, d); err != nil {
				return err
			}
		}

		return nil
	})
}

func storeDayFromHours(ctx context.Context, q *dbsqlc.Queries, day time.Time) error {
	rows, err := q.WeatherHoursBetween(ctx, dbsqlc.WeatherHoursBetweenParams{
		FromTs: day.Unix(),
		ToTs:   day.AddDate(0, 0, 1).Unix(),
	})
	if err != nil {
		return fmt.Errorf("weather: read hours: %w", err)
	}

	if len(rows) < minWeatherHours {
		return nil
	}

	var sum float64
	for _, r := range rows {
		sum += r.TempC
	}

	err = q.UpsertWeather(ctx, dbsqlc.UpsertWeatherParams{Day: tz.DateString(day), MeanC: sum / float64(len(rows))})
	if err != nil {
		return fmt.Errorf("weather: store day: %w", err)
	}

	return nil
}

// forecast reads yr.no's hours. It returns none when they have not changed.
func (w *Weather) forecast(ctx context.Context) ([]weatherHour, error) {
	q := url.Values{
		"lat": {strconv.FormatFloat(w.Latitude, 'f', 4, 64)},
		"lon": {strconv.FormatFloat(w.Longitude, 'f', 4, 64)},
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, w.ForecastURL+"?"+q.Encode(), nil)
	if err != nil {
		return nil, fmt.Errorf("build request: %w", err)
	}

	req.Header.Set("User-Agent", metNoUserAgent)

	if w.lastModified != "" {
		req.Header.Set("If-Modified-Since", w.lastModified)
	}

	resp, err := w.HTTP.Do(req)
	if err != nil {
		return nil, fmt.Errorf("request: %w", err)
	}
	defer func() { _ = resp.Body.Close() }()

	if resp.StatusCode == http.StatusNotModified {
		return nil, nil
	}

	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("HTTP %d from %s", resp.StatusCode, req.URL.Host)
	}

	var data struct {
		Properties struct {
			Timeseries []struct {
				Time time.Time `json:"time"`
				Data struct {
					Instant struct {
						Details struct {
							AirTemperature *float64 `json:"air_temperature"`
						} `json:"details"`
					} `json:"instant"`
				} `json:"data"`
			} `json:"timeseries"`
		} `json:"properties"`
	}

	if err := json.NewDecoder(io.LimitReader(resp.Body, maxReplyBytes)).Decode(&data); err != nil {
		return nil, fmt.Errorf("decode reply from %s: %w", req.URL.Host, err)
	}

	hours := make([]weatherHour, 0, len(data.Properties.Timeseries))

	for _, p := range data.Properties.Timeseries {
		if temp := p.Data.Instant.Details.AirTemperature; temp != nil {
			hours = append(hours, weatherHour{at: p.Time, temp: *temp})
		}
	}

	if len(hours) == 0 {
		return nil, ErrEmpty
	}

	w.lastModified = resp.Header.Get("Last-Modified")

	return hours, nil
}

// Archive fills past days yr.no never saw, which it cannot provide because it only
// looks forward. It keeps days already stored, so a rerun changes no history.
func (w *Weather) Archive(ctx context.Context, from, to time.Time) error {
	q := w.query()
	q.Set("start_date", tz.DateString(from))
	q.Set("end_date", tz.DateString(to))

	return w.store(ctx, w.ArchiveURL+"?"+q.Encode())
}

func (w *Weather) store(ctx context.Context, rawURL string) error {
	var data struct {
		Daily struct {
			Time []string   `json:"time"`
			Mean []*float64 `json:"temperature_2m_mean"`
		} `json:"daily"`
	}

	if err := getJSON(ctx, w.HTTP, rawURL, &data); err != nil {
		return fmt.Errorf("weather: %w", err)
	}

	if len(data.Daily.Time) == 0 || len(data.Daily.Time) != len(data.Daily.Mean) {
		return fmt.Errorf("weather: %w", ErrEmpty)
	}

	return w.DB.Tx(ctx, func(q *dbsqlc.Queries) error {
		for i, day := range data.Daily.Time {
			if data.Daily.Mean[i] == nil {
				continue
			}

			err := q.InsertWeatherIfMissing(ctx, dbsqlc.InsertWeatherIfMissingParams{Day: day, MeanC: *data.Daily.Mean[i]})
			if err != nil {
				return fmt.Errorf("weather: store: %w", err)
			}
		}

		return nil
	})
}

// SupplierClient is the part of the NextEnergy client this package uses.
type SupplierClient interface {
	Usage(ctx context.Context, day time.Time, u nextenergy.Utility) (nextenergy.Day, error)
	Fees(ctx context.Context, day time.Time) ([]nextenergy.Fee, error)
	Invoices(ctx context.Context) ([]nextenergy.Invoice, error)
	Contract(ctx context.Context) (nextenergy.Contract, error)
}

// Supplier stores NextEnergy's data.
type Supplier struct {
	DB     *db.DB
	Client SupplierClient
}

// Day reads and stores one local day. The day row lands in one transaction with
// its hours, so a row always means the day is whole.
func (s *Supplier) Day(ctx context.Context, day time.Time, hasGas bool) error {
	elec, err := s.Client.Usage(ctx, day, nextenergy.Electricity)
	if err != nil {
		return fmt.Errorf("supplier %s: %w", tz.DateString(day), err)
	}

	if elec.Missing() {
		// A re-read that says "not delivered" must not wipe a day that was.
		rows, err := s.DB.SupplierDaysBetween(ctx, dbsqlc.SupplierDaysBetweenParams{
			FromDay: tz.DateString(day),
			ToDay:   tz.DateString(day),
		})
		if err != nil {
			return fmt.Errorf("supplier: stored day: %w", err)
		}

		if len(rows) > 0 && rows[0].Status != elec.Status {
			return nil
		}
	}

	var gasHours []nextenergy.Hour

	if hasGas && !elec.Missing() {
		gas, err := s.Client.Usage(ctx, day, nextenergy.Gas)
		if err != nil {
			return fmt.Errorf("supplier %s: %w", tz.DateString(day), err)
		}

		gasHours = gas.Hours
	}

	return s.DB.Tx(ctx, func(q *dbsqlc.Queries) error {
		err := q.UpsertSupplierDay(ctx, dbsqlc.UpsertSupplierDayParams{
			Day:             tz.DateString(day),
			Status:          elec.Status,
			ElecKwh:         elec.Elec.Volume,
			ElecDeliveryEur: elec.Elec.Delivery,
			ElecTaxEur:      elec.Elec.Tax,
			ElecFixedEur:    elec.Elec.Fixed,
			ElecTotalEur:    elec.TotalElec,
			GasM3:           elec.Gas.Volume,
			GasDeliveryEur:  elec.Gas.Delivery,
			GasTaxEur:       elec.Gas.Tax,
			GasFixedEur:     elec.Gas.Fixed,
			GasTotalEur:     elec.TotalGas,
			FetchedAt:       time.Now().Unix(),
		})
		if err != nil {
			return fmt.Errorf("supplier: store day: %w", err)
		}

		if err := storeHours(ctx, q, elecKey, elec.Hours); err != nil {
			return err
		}

		return storeHours(ctx, q, gasKey, gasHours)
	})
}

func storeHours(ctx context.Context, q *dbsqlc.Queries, utility string, hours []nextenergy.Hour) error {
	for _, h := range hours {
		err := q.UpsertSupplierHour(ctx, dbsqlc.UpsertSupplierHourParams{
			Utility:   utility,
			HourStart: h.Start.Unix(),
			Volume:    h.Volume,
		})
		if err != nil {
			return fmt.Errorf("supplier: store hour: %w", err)
		}
	}

	return nil
}

// Recent re-reads the last week, because NextEnergy delivers about a day late and
// can correct earlier days, and then fills older days an outage left out. Today is
// never delivered yet.
func (s *Supplier) Recent(ctx context.Context, today time.Time, hasGas bool) error {
	today = tz.Day(today)
	from := today.AddDate(0, 0, -recentDays)

	for d := from; d.Before(today); d = d.AddDate(0, 0, 1) {
		err := s.Day(ctx, d, hasGas)
		if err == nil {
			continue
		}

		if !errors.Is(err, nextenergy.ErrEmptyReply) {
			return err
		}

		// Delivery runs about a day late, and an undelivered day answers empty.
		// An empty day newer than every delivered one is not late yet.
		delivered, dbErr := s.delivered(ctx, from, today)
		if dbErr != nil {
			return dbErr
		}

		if len(delivered) == 0 || tz.DateString(d) < slices.Max(delivered) {
			return err
		}

		break
	}

	return s.catchUp(ctx, from, hasGas)
}

// delivered lists the stored days in [from, to] that NextEnergy has delivered.
func (s *Supplier) delivered(ctx context.Context, from, to time.Time) ([]string, error) {
	rows, err := s.DB.SupplierDaysBetween(ctx, dbsqlc.SupplierDaysBetweenParams{
		FromDay: tz.DateString(from),
		ToDay:   tz.DateString(to),
	})
	if err != nil {
		return nil, fmt.Errorf("supplier: stored days: %w", err)
	}

	var days []string

	for _, r := range rows {
		if r.Status != "MISS" {
			days = append(days, r.Day)
		}
	}

	return days, nil
}

// catchUp reads the gaps before a day, newest first, back to the oldest delivered
// day in reach. What lies before that is history, which only a backfill reads.
func (s *Supplier) catchUp(ctx context.Context, before time.Time, hasGas bool) error {
	last := before.AddDate(0, 0, -1)

	delivered, err := s.delivered(ctx, before.AddDate(0, 0, recentDays-catchUpDays), last)
	if err != nil || len(delivered) == 0 {
		return err
	}

	for d := last; tz.DateString(d) > slices.Min(delivered); d = d.AddDate(0, 0, -1) {
		if slices.Contains(delivered, tz.DateString(d)) {
			continue
		}

		// The recent days just answered, so an empty old day is one NextEnergy does
		// not have, and it must not fail every poll until it ages out.
		if err := s.Day(ctx, d, hasGas); err != nil && !errors.Is(err, nextenergy.ErrEmptyReply) {
			return err
		}
	}

	return nil
}

// Backfill reads each missing day in [from, to), newest first because recent days
// matter most, and an unanswerable old day must not stop everything after it. It
// stops at the first failure, so a broken session never runs on against a real
// account. Running it again resumes at the newest day still missing. progress may
// be nil.
func (s *Supplier) Backfill(ctx context.Context, from, to time.Time, progress func(day time.Time)) error {
	rows, err := s.DB.SupplierDaysBetween(ctx, dbsqlc.SupplierDaysBetweenParams{
		FromDay: tz.DateString(from),
		ToDay:   tz.DateString(to),
	})
	if err != nil {
		return fmt.Errorf("backfill: stored days: %w", err)
	}

	stored := make(map[string]bool, len(rows))
	oldest := ""

	for _, r := range rows {
		stored[r.Day] = r.Status != "MISS"
		if stored[r.Day] && (oldest == "" || r.Day < oldest) {
			oldest = r.Day
		}
	}

	contract, err := s.Client.Contract(ctx)
	if err != nil {
		return fmt.Errorf("backfill: %w", err)
	}

	first := tz.Day(from)

	for d := tz.Day(to).AddDate(0, 0, -1); !d.Before(first); d = d.AddDate(0, 0, -1) {
		day := tz.DateString(d)
		if stored[day] {
			continue
		}

		if err := s.Day(ctx, d, contract.HasGas); err != nil {
			// A contract can begin before NextEnergy's history. An empty day older
			// than every answered day is that start, and not a broken session.
			if errors.Is(err, nextenergy.ErrEmptyReply) && oldest != "" && day < oldest {
				return nil
			}

			return fmt.Errorf("backfill: %w", err)
		}

		if oldest == "" || day < oldest {
			oldest = day
		}

		if progress != nil {
			progress(d)
		}
	}

	return nil
}

// Account refreshes fees and bills. Bills are replaced whole, because nothing
// stored identifies one bill.
func (s *Supplier) Account(ctx context.Context, today time.Time) error {
	fees, err := s.Client.Fees(ctx, today)
	if err != nil {
		return fmt.Errorf("supplier fees: %w", err)
	}

	bills, err := s.Client.Invoices(ctx)
	if err != nil {
		return fmt.Errorf("supplier invoices: %w", err)
	}

	return s.DB.Tx(ctx, func(q *dbsqlc.Queries) error {
		for _, f := range fees {
			err := q.UpsertFee(ctx, dbsqlc.UpsertFeeParams{
				Utility:   f.Utility.String(),
				ValidFrom: f.ValidFrom,
				ValidTo:   f.ValidTo,
				EurExVat:  f.EURExVAT,
			})
			if err != nil {
				return fmt.Errorf("supplier: store fee: %w", err)
			}
		}

		if err := q.DeleteBills(ctx); err != nil {
			return fmt.Errorf("supplier: clear bills: %w", err)
		}

		for _, b := range bills {
			err := q.InsertBill(ctx, dbsqlc.InsertBillParams{
				Kind:        b.Kind,
				PeriodStart: b.PeriodStart,
				PeriodEnd:   b.PeriodEnd,
				Due:         b.Due,
				AmountEur:   b.AmountEUR,
				Paid:        boolInt(b.Paid),
				Credited:    boolInt(b.Credited),
			})
			if err != nil {
				return fmt.Errorf("supplier: store bill: %w", err)
			}
		}

		return nil
	})
}

func boolInt(b bool) int64 {
	if b {
		return 1
	}

	return 0
}
