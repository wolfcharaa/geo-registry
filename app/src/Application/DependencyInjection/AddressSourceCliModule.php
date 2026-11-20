<?php

declare(strict_types=1);

namespace App\Application\DependencyInjection;

use Amp\Http\Client\HttpClient;
use App\Config\AddressSourceConfig;
use App\Config\ConsoleConfig;
use App\Config\PostgresConfig;
use App\Infrastructure\Http\AmpHttpClientFactory;
use App\Infrastructure\Postgres\PdoConnectionFactory;
use App\Module\AddressRegistry\Feature\DataMos\Infrastructure\BsonDocumentStream;
use App\Module\AddressRegistry\Feature\DataMos\Infrastructure\DataMosAddressRegistryEnricher;
use App\Module\AddressRegistry\Feature\DataMos\Infrastructure\DataMosAddressRegistryImporter;
use App\Module\AddressRegistry\Feature\DataMos\Infrastructure\DataMosSnapshotDownloader;
use App\Module\AddressRegistry\Feature\DataMos\UserInterface\Cli\DownloadDataMosAddressRegistryCommand;
use App\Module\AddressRegistry\Feature\DataMos\UserInterface\Cli\EnrichAddressSearchFromDataMosCommand;
use App\Module\AddressRegistry\Feature\DataMos\UserInterface\Cli\ImportDataMosAddressRegistryCommand;
use App\Module\AddressRegistry\Feature\Osm\Infrastructure\OsmAddressAliasImporter;
use App\Module\AddressRegistry\Feature\Osm\UserInterface\Cli\ImportOsmAddressAliasesCommand;
use PDO;
use Symfony\Component\Console\Command\Command;
use Thesis\Dic;
use Thesis\Dic\Module;
use Thesis\Dic\Ref;
use Thesis\SymfonyConsoleModule\AutoconfigureCommands;

/** @implements Module<list<Ref<Command>>> */
final readonly class AddressSourceCliModule implements Module
{
    public function __construct(
        private PostgresConfig $postgresConfig,
        private AddressSourceConfig $addressSourceConfig,
        private ConsoleConfig $consoleConfig,
    ) {}

    /** @return list<Ref<Command>> */
    public function configure(Dic $dic): array
    {
        $dic->apply(new AutoconfigureCommands());

        $connectionFactory = $dic->object(PdoConnectionFactory::class);
        $connection = $dic
            ->object(PDO::class, [$connectionFactory, 'create'])
            ->arg('databaseDsn', $dic->value($this->postgresConfig->dsn));
        $enricher = $dic
            ->object(DataMosAddressRegistryEnricher::class)
            ->args([
                'db' => $connection,
                'regionCode' => $dic->value($this->addressSourceConfig->moscowRegionCode),
            ]);
        $importer = $dic
            ->object(DataMosAddressRegistryImporter::class)
            ->args([
                'db' => $connection,
                'bsonDocuments' => $dic->object(BsonDocumentStream::class),
            ]);
        $httpClient = $dic->object(
            HttpClient::class,
            static fn(): HttpClient => AmpHttpClientFactory::create(120),
        );
        $snapshotDownloader = $dic
            ->object(DataMosSnapshotDownloader::class)
            ->args([
                'httpClient' => $httpClient,
                'userAgent' => $this->consoleConfig->userAgent,
            ]);
        $osmImporter = $dic
            ->object(OsmAddressAliasImporter::class)
            ->args([
                'db' => $connection,
                'regionCode' => $dic->value($this->addressSourceConfig->moscowRegionCode),
            ]);

        return [
            $dic
                ->object(DownloadDataMosAddressRegistryCommand::class)
                ->args([
                    'downloader' => $snapshotDownloader,
                    'defaultDestination' => $dic->value($this->addressSourceConfig->dataMosAddressRegistrySource),
                    'defaultApiKey' => $dic->value($this->addressSourceConfig->dataMosApiKey),
                ]),
            $dic
                ->object(ImportDataMosAddressRegistryCommand::class)
                ->args([
                    'importerProvider' => $dic->provider($importer),
                    'enricherProvider' => $dic->provider($enricher),
                    'defaultSource' => $dic->value($this->addressSourceConfig->dataMosAddressRegistrySource),
                ]),
            $dic
                ->object(EnrichAddressSearchFromDataMosCommand::class)
                ->arg('enricherProvider', $dic->provider($enricher)),
            $dic
                ->object(ImportOsmAddressAliasesCommand::class)
                ->args([
                    'importerProvider' => $dic->provider($osmImporter),
                    'defaultSource' => $dic->value($this->addressSourceConfig->osmAddressAliasesSource),
                ]),
        ];
    }
}
