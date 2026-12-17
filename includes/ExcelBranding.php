<?php

declare(strict_types=1);

final class ExcelBranding
{
    public static function addDiconLogo($sheet): ?string
    {
        if (!Database::columnExists('cotizacion_empresa_emisora', 'logo_base64')
            || !Database::columnExists('cotizacion_empresa_emisora', 'ruc')) {
            return null;
        }

        $stmt = Database::connection()->prepare(
            "SELECT TOP 1 logo_base64
             FROM dbo.cotizacion_empresa_emisora
             WHERE ruc = ? AND logo_base64 IS NOT NULL
             ORDER BY id_emisora"
        );
        $stmt->execute(['20468246954']);
        $logo = $stmt->fetchColumn();
        if (!is_string($logo) || $logo === '') {
            return null;
        }

        $mime = 'image/png';
        $encoded = $logo;
        if (preg_match('#^data:(image/(?:png|jpe?g|gif|bmp));base64,(.*)$#is', $logo, $matches)) {
            $mime = strtolower($matches[1]);
            $encoded = $matches[2];
        }

        $bytes = base64_decode(preg_replace('/\s+/', '', $encoded), true);
        if ($bytes === false || $bytes === '') {
            error_log('[ExcelBranding] El logo configurado para DICON no es base64 válido.');
            return null;
        }

        $extension = [
            'image/png' => 'png',
            'image/jpeg' => 'jpg',
            'image/jpg' => 'jpg',
            'image/gif' => 'gif',
            'image/bmp' => 'bmp',
        ][$mime] ?? null;
        if ($extension === null) {
            error_log('[ExcelBranding] Formato de logo de DICON no compatible con Excel.');
            return null;
        }

        $temporaryPath = tempnam(sys_get_temp_dir(), 'dicon_logo_');
        if ($temporaryPath === false) {
            error_log('[ExcelBranding] No se pudo crear el archivo temporal del logo.');
            return null;
        }

        if (file_put_contents($temporaryPath, $bytes, LOCK_EX) !== strlen($bytes)) {
            self::removeTemporaryFile($temporaryPath);
            error_log('[ExcelBranding] No se pudo escribir el archivo temporal del logo.');
            return null;
        }

        $imagePath = $temporaryPath . '.' . $extension;
        if (!rename($temporaryPath, $imagePath)) {
            self::removeTemporaryFile($temporaryPath);
            error_log('[ExcelBranding] No se pudo preparar el archivo temporal del logo.');
            return null;
        }

        $drawing = new \PhpOffice\PhpSpreadsheet\Worksheet\Drawing();
        $drawing->setName('DICON');
        $drawing->setDescription('Logo DICON');
        $drawing->setPath($imagePath);
        $drawing->setCoordinates('A1');
        $drawing->setHeight(48);
        $drawing->setWorksheet($sheet);
        $sheet->getRowDimension(1)->setRowHeight(38);

        return $imagePath;
    }

    public static function removeTemporaryFile(?string $path): void
    {
        if ($path !== null && is_file($path) && !unlink($path)) {
            error_log('[ExcelBranding] No se pudo eliminar el archivo temporal del logo.');
        }
    }
}
